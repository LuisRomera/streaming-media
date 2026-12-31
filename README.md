<img src="frontend/public/icon.svg" alt="" width="72">

# Streaming Media

Your own films, TV shows, documentaries, music and photos, on all your devices. You install the
server on a computer at home, tell it which folders to use, and watch from the browser, the phone, the
television or the watch. Away from home too, with [Tailscale](#with-tailscale). The server needs no
account, and your files stay on your computer.

**[Download](https://github.com/LuisRomera/streaming-media/releases/latest)** · [Install](#install) ·
[First steps](#first-steps) · [Away from home](#access-from-outside)

## What it does

- **Films, shows and documentaries**: posters, plots and cast, continue where you left it on another
  device, qualities, audio tracks, subtitles, and a button to skip the opening of episodes.
- **Music**: albums, artists, playlists, favorites, live radio stations, and lyrics in the apps of Apple.
- **Photos and their videos**: by date, albums, a map, memories of today's date, and links to share an
  album. The apps for the phone can copy its photos to the server.
- **Files**: upload, rename, move and delete, with a trash that keeps things for 30 days. With Docker,
  the server can't change your files unless you allow it: see [Your files](#your-files).
- **From anywhere**: with [Tailscale](#with-tailscale), free for personal use, you reach your server from
  outside your network, encrypted and without opening ports on the router. The apps of Android and Apple
  change by themselves between the address of home and the one for outside.
- Search in everything, duplicates, and editing the details of any file.

## How it works

```
 folders with your files  ->  server  ->  browser, phones, televisions, watch
                               |  database, thumbnails and artwork (its own folder)
                               |  ffmpeg converts what a device can't play
```

1. The **server** scans the folders that you choose and watches them for changes. What it learns is kept
   in its own folder: your files aren't moved or copied.
2. The **apps and the web page** connect to the address of the server, `http://SERVER_IP:8096`, with its
   password. There is a single password and everybody shares the same library, favorites and progress.
3. Each video is sent as it is if the device can play it. If not, the server converts it while you watch.
4. Outside, it only asks for [posters, covers and subtitles](#online-metadata), and only sends what is
   needed to find them. Radio stations are played straight from the internet.

The computer of the server has to be on to watch something, except what you downloaded in an app.

The server is made in Rust (axum, SQLite, ffmpeg) and the web page in React.

## Install

First the **server**, on one computer only. Then the **apps**, on the devices where you want to watch.

### 1. The server

Choose one of these two:

| | For whom |
| --- | --- |
| **A. The application for Windows, Linux or macOS** | The simplest. It comes with everything |
| **B. Docker** | A NAS, or a computer that is always on, without a screen |

#### A. With the application

1. Download the one for your computer:

   | Computer | File |
   | --- | --- |
   | Windows 10 or 11 | [Streaming-Media-Windows.exe](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Windows.exe) |
   | Mac with an Apple processor (M1 or later) | [Streaming-Media-macOS-Apple-Silicon.dmg](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-macOS-Apple-Silicon.dmg) |
   | Mac with an Intel processor | [Streaming-Media-macOS-Intel.dmg](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-macOS-Intel.dmg) |
   | Ubuntu, Debian, Mint | [Streaming-Media-Linux-x64.deb](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Linux-x64.deb) · [ARM](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Linux-ARM64.deb) |
   | Fedora, openSUSE | [Streaming-Media-Linux-x64.rpm](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Linux-x64.rpm) · [ARM](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Linux-ARM64.rpm) |
   | Other Linux | [Streaming-Media-Linux-x64.AppImage](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Linux-x64.AppImage), after giving it permission to run: `chmod +x` |

2. Install it. The system warns that it doesn't know who made it, because the installers aren't signed
   with a paid certificate. In Windows, *More info > Run anyway*. In macOS, after the first try,
   *System Settings > Privacy & Security > Open Anyway*.
3. Open it and choose **Use this computer as the server**. Add the folders with your files and press
   **Start**. If the system asks whether other devices may connect, say yes.
4. It shows the **address** and the **password** for your other devices.

It keeps working after closing its window, with an icon next to the clock or in the menu bar. More in
[desktop/README.md](desktop/README.md).

#### B. With Docker

Requires Docker Compose 2.20 or later. The first time takes several minutes, because it compiles the server.

```sh
git clone https://github.com/LuisRomera/streaming-media.git
cd streaming-media
cp .env.example .env      # set the media folders and a password
docker compose up -d --build
```

In `.env`, write at least `VIDEOS_DIR`, `PHOTOS_DIR` and `MUSIC_DIR`, which must exist, and
`AUTH_PASSWORD`. `PUID` and `PGID` are the user that owns those files (`id -u` and `id -g`).

Open `http://SERVER_IP:8096`. If `AUTH_PASSWORD` is empty, the generated password is in
`docker compose logs app`.

Everything the server saves is in the `data` volume: the database, `media.db`, and the thumbnails.
It must be on a local disk, not in a network folder; your media can be anywhere.

### 2. The apps

None is compulsory: any browser can open `http://SERVER_IP:8096`.

| To watch it on | How |
| --- | --- |
| Another computer | The same [application](#a-with-the-application), choosing **Connect to a server** |
| Android phones and tablets, Android TV, Google TV | [Streaming-Media-Android.apk](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Android.apk), for Android 8 or later. Open it in the device and allow installing from there. [More](android/README.md) |
| LG and Samsung televisions (2020 or later) | Without installing anything, `http://SERVER_IP:8096/tv/` in the browser of the television. To have its icon, [follow these steps](tv/README.md) |
| iPhone, iPad, Apple TV, Apple Watch | They aren't in the App Store and Apple doesn't allow a file to install them: they are [built with Xcode](apple/README.md#build), on a Mac. Without one, open the address in Safari |

### 3. Away from home, with Tailscale

Optional. Tailscale puts your server and your devices in the same private network, wherever they are:

1. Install [Tailscale](https://tailscale.com/download) on the computer of the server and on your phone,
   tablet or computer, and sign in with the same account on all of them.
2. Only with Docker, write the Tailscale address of the server in `.env`, as
   `REMOTE_URL=http://100.101.102.103:8096`, and run `docker compose up -d`.
3. Open the app once at home, so that it learns that address. From then on it works outside too. In a
   browser, open `http://100.101.102.103:8096`, with the address of your server.

[With Tailscale](#with-tailscale) has the details, the exit nodes, and what to do with televisions of LG
and Samsung, which can't have it.

## First steps

1. Enter with the password and open **Libraries**. Add one of each type (movies, TV shows, documentaries,
   music, photos) with its folders. The scan starts by itself, and you can watch while it works.
2. Optional, in **Settings**: a free [TMDB key](#online-metadata), to have posters and plots.
3. With Docker, to upload, rename or delete from the apps, [let the server change your files](#your-files).

The names of the files tell the server what they are. These work, among others:

```
Movies/Arrival (2016).mkv
Shows/Fargo (2014)/Season 1/Fargo - S01E01.mkv
```

Music is ordered by the tags of each song, and photos by the date they were taken.

## Update

With the application, download the new one and install it over the old one: your data stay. With Docker,
in the folder of the project:

```sh
git pull
docker compose up -d --build
```

Android updates the same way, with the new `.apk`. Make a [copy](#backups) before a big change.

### Update from PostgreSQL

Earlier versions kept their data in PostgreSQL. The first time, start with this command, keeping
`DATABASE_URL`, `DB_NETWORK` and `POSTGRES_PASSWORD` in your `.env`:

```sh
docker compose -f docker-compose.yml -f docker-compose.import.yml --profile with-db up -d --build
```

Leave out `--profile with-db` if PostgreSQL is in a container of your own. The server copies
everything (libraries, favorites, albums, playlists, progress, corrected dates, trash…) before
starting, which may take a minute or two, and says so in `docker compose logs app`. PostgreSQL is
only read. If something fails, the server doesn't start and explains why.

Check that everything is there. From then on use the normal command, and when you no longer want
to go back, stop PostgreSQL and remove those three lines from `.env`:

```sh
docker compose -f docker-compose.yml -f docker-compose.import.yml --profile with-db rm -sf postgres
```

Its data stay in the volume `postgres` until you delete it.

## Backups

With the application, quit it and copy the folder `server` of [its data](desktop/README.md#use-it). With
Docker, this makes a copy of the database while the server is running, and takes it out of the container:

```sh
docker compose exec app streaming-media backup /data/backup.db
docker compose cp app:/data/backup.db ./media-backup.db
docker compose exec app rm /data/backup.db
```

It has favorites, albums, playlists, progress and corrected dates. Thumbnails and most of the artwork
can be made again, so they aren't in it. The images that you chose yourself, for radio stations, albums
or posters, are in the folder `/data/artwork`: copy it too with
`docker compose cp app:/data/artwork ./media-artwork`. To put a copy back:

```sh
docker compose stop app
docker compose run --rm --no-deps -v ./media-backup.db:/backup.db:ro app \
  sh -c 'rm -f /data/media.db-wal /data/media.db-shm && cp /backup.db /data/media.db'
docker compose up -d
```

## Your files

With the application for computers, the server can do with your files the same as your user: upload,
rename, move and delete. It only does it when you ask for it.

With Docker, `MEDIA_MODE=ro` (default) mounts the media read-only: the server cannot modify anything.
With `MEDIA_MODE=rw` you can upload files, the Files page can copy, rename, move and delete, *Edit details* can change the
name of a file, and the extra copies of a film can go to Trash. Thumbnails, artwork and
metadata are always stored in the `data` volume. Where this page asks for `MEDIA_MODE=rw` or
`PHOTOS_MODE=rw`, it is only for Docker.

What you delete goes to **Trash** for 30 days, with its favorites, albums, playlists and progress,
and can be put back where it was. It is kept in a hidden folder, `.smtrash`, of the same media
folder, so it takes up space until it is deleted for good.

## Password

The password can be changed in *Settings*. If you forget it, the first screen of the application makes
a new one: *Server and folders…* in its icon, and *I forgot it*.

With Docker, `AUTH_PASSWORD` is ignored once you change it. To go back to it:

```sh
docker compose exec app streaming-media reset-password
docker compose restart app
```

## Access from outside

The server listens on every interface of the host, protected by the password, over plain
HTTP. Don't forward the port directly on your router.

### With Tailscale

It puts the server and your devices in the same private network wherever they are, encrypted,
without opening anything on the router. It is free for personal use.

1. Install [Tailscale](https://tailscale.com/download) on the computer of the server, and on each
   phone, tablet or computer. Sign in with Google, Apple, Microsoft or GitHub, with **the same
   account** on all of them. It is an account of Tailscale: this server never sees it, and still asks
   for its own password.
2. Look at the address of the server in Tailscale. It is like `100.101.102.103`.
3. Only with Docker, which hides that network from the server: write it in `.env` as
   `REMOTE_URL=http://100.101.102.103:8096` and run `docker compose up -d`. The application for
   computers finds it by itself.

The apps learn that address when they connect at home. From then on they use the one of home while
it answers, and the other one when it doesn't. It can also be written by hand: *More > Away from
home* in Android, and *Edit Server > Away from home* in the apps of Apple. In a browser, open
`http://100.101.102.103:8096`.

#### Connect it and choose an exit node from the apps

With an exit node, everything in the device goes out to the Internet through another of your
computers. The server doesn't need it. First, a computer has to offer itself in its Tailscale (*Run
as exit node*) and you have to accept it in the [console](https://login.tailscale.com/admin/machines).

| App | Where | How |
| --- | --- | --- |
| Windows, Linux, macOS | First screen, or *Server and folders…* in its icon next to the clock or in the menu bar | Connects and shows the nodes. In Linux run once `sudo tailscale set --operator=$USER` |
| Android, Android TV | *More > VPN*; in televisions, *Settings > VPN* | Connects and shows the nodes that the server sees. If the server is in Docker, which can't see them, write the name |
| iPhone, iPad, Mac | *Settings > VPN* | Apple only lets Tailscale do it through the Shortcuts app: the screen says which three shortcuts to make, only once |
| Apple TV | In the application of Tailscale | |

#### Televisions of LG and Samsung

They can't have Tailscale or any VPN. At home they don't need it. In another house there are two ways:

- **With a computer there**: open the application for Windows, Linux or macOS, connect it to the
  Tailscale address of the server and turn on *Share it with the televisions of this network*. It
  says the address to write in the television. The computer has to be on. Anyone in that network can
  reach the server, which still asks for its password.
- **Without one**: [Tailscale Funnel](https://tailscale.com/kb/1223/funnel) gives the server an
  address with `https` that works anywhere. Run `tailscale funnel --bg 8096` on its computer, and
  write the address that it shows. **The server is then open to the whole Internet**, protected only
  by its password: use a long one, and never with `AUTH_DISABLED`. It is slower, and large films may
  stop. To close it: `tailscale funnel --https=443 off`.

### With a proxy

Another way is an HTTPS reverse proxy. It must keep the `Host` header, send
`X-Forwarded-Proto` and not buffer responses.

## Online metadata

- **TMDB**: add your key and language in *Settings* for posters, plots and cast. The key is
  checked, stored in the database and used at once. `TMDB_API_KEY` and `TMDB_LANGUAGE` are the
  defaults while nothing is saved there. Without a key, titles, local `NAME-poster.jpg` images
  and video frames are used.
- **Music**: artist and album names are sent to MusicBrainz, Cover Art Archive, Wikidata and
  Wikipedia. Set `MUSIC_METADATA=false` to disable it.
- **OpenSubtitles**: to download subtitles, create a free account and an API key at
  [opensubtitles.com](https://www.opensubtitles.com/consumers) and write them in *Settings* with
  your languages. When a video has no subtitles in the first of them, they are looked for the first
  time you open it; you can also choose others in the player. They are stored in the database, not
  next to your files. The free account has a daily limit of downloads. The server sends the title,
  the year and a fingerprint of the file.

## Notes

- **Skip intro**: the server listens to the first ten minutes of the episodes of each season and looks
  for the part that repeats. It needs at least two episodes and works in the background after each
  scan. Set `DETECT_INTROS=false` to disable it.
- **Live Photos**: a photo and a clip of six seconds or less with the same name in the same folder are
  shown as one.
- *Music > For you* has the history and the playlists that fill themselves, the same in the web and the
  apps. A song counts after 20 seconds, or half of it if it is shorter.
- The heart of a song adds it to the playlist *Favorites*, which is made the first time and is the
  same in the web and the apps.
- *Edit details*, in the menu of any song, album, photo, film, show or episode, changes its texts, date
  or place, and the name of its files. It is stored in the database and stays after new scans; *Also
  write into the file* is for other programs to see it too, in photos and songs. The name and the file
  itself require write access (`MEDIA_MODE=rw`, or `PHOTOS_MODE=rw` for photos).
- *Upload*, in the menu and in each section, adds films, shows, documentaries, photos and music. For
  videos the server reads the name of the file and proposes the title, year, season and episode; you
  correct them, and it is saved in its folder (`Title (Year)/`, `Show/Season 01/`) with the name that
  the scanner understands, subtitles included. Photos and music keep their name. What is already there
  is skipped and never replaced. It needs a library of that type and `MEDIA_MODE=rw`, or
  `PHOTOS_MODE=rw` for photos.
- *Movies > Duplicates*, and the same in shows and documentaries, lists the films and episodes that have
  several files, in any quality or language. You choose which one stays, and the others go to Trash.
- *Movies > Unrecognized* lists the videos that TMDB doesn't know and those that can't be read. You can
  look for the right one, write the details yourself or leave them as they are.
- *Music > Radio* plays stations live from the internet. It starts with thirty, most of them from Spain
  (RockFM, LOS40, Cadena 100…), and you can add, edit or remove them. An address must be the one of
  the sound itself, in MP3 or AAC, and start with `https://`. Each device connects directly to the station,
  which sees its address, and not through your server. Each one can have an image, a logo or a photo,
  that you choose when you add or edit it. The first time it starts, the server downloads the logos of
  the ones it comes with, and keeps them.
- *Photos > Ignored dates* marks dates that mean nothing (such as the day of a bulk copy);
  their photos go to the end of the timeline as "No date", or are left out of it.
- Photo dates can be corrected from the selection bar or a photo's details. Corrections are
  stored in the database; writing them into the files too requires `PHOTOS_MODE=rw`. So does copying
  photos from the iPhone app (see `apple/README.md`).
- *Photos > Map* groups the photos by where they were taken. The browser asks OpenStreetMap for
  the map itself, so its servers see your address and the area you look at. Your photos aren't sent.
- *Photos > Duplicates* lists files with exactly the same content. You choose which copy stays;
  nothing is deleted without asking. The server compares both files byte by byte before moving
  one to Trash, and the kept file inherits its albums and favorite. Requires `PHOTOS_MODE=rw`.
- *Share with a link*, in the menu of an album, creates an address (`/s/...`) that shows only that
  album, without a password, for the time you choose. You can stop it earlier. It uses the address
  you have open, so to share it outside home open the web with your public one. Photos are sent
  without their location; videos are the original files, with whatever date and place they have.
- Camera RAW files are shown through their embedded preview.
- Many folders can exceed the kernel's watch limit; Libraries then shows a warning. Raise it
  with `sudo sysctl fs.inotify.max_user_watches=524288`.

## Development

Requires Rust, Node 22 and ffmpeg. `heif-convert` is needed for HEIC and
`exiftool` to write dates into files.

```sh
cd backend && MEDIA_ROOTS=/path cargo run
cd frontend && npm ci && npm run dev          # proxies /api to port 8096
cd tv && npm ci && npm run build               # the one for televisions, after building the frontend
```

```sh
cd backend && cargo test && cargo clippy --all-targets
cd frontend && npm test && npm run build
```

Each test uses its own database, in a temporary folder. `node desktop/scripts/check.mjs PROGRAM` uses a
compiled server from beginning to end, on any system.
