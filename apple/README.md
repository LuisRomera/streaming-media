# Streaming Media for Apple platforms

Native SwiftUI apps for iPhone, iPad, Mac, Apple TV and Apple Watch. They use the Rust server in `../backend` through its existing HTTP API.

| Target | Minimum | What it does |
| --- | --- | --- |
| `MediaApp-iOS` | iOS / iPadOS 17 | Everything, including downloads, photo backup and Apple Watch sync |
| `MediaApp-macOS` | macOS 14 | Everything except photo backup and Apple Watch sync |
| `MediaApp-tvOS` | tvOS 17 | Video, music, photos and slideshows. Streaming only |
| `MediaApp-watchOS` | watchOS 10 | All the music, videos and photos of the server, what is stored on the watch, and a remote for the iPhone. Embedded in the iOS app |

## Build

Needs Xcode 26.1 or later (built and tested with 27.3) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
cd apple && xcodegen generate && open MediaApp.xcodeproj
```

The project is generated from `project.yml`. Don't edit the `.xcodeproj`: it isn't in git. Run `xcodegen generate` again after adding files.

Tests of the shared code run on the Mac without a simulator or a server:

```bash
cd apple/Packages && swift test
```

If `xcodebuild` or `swift test` complain about the Command Line Tools, prefix the command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

### Signing

The simulators and your own Mac need no account. For real devices:

1. `cp Config/Local.xcconfig.example Config/Local.xcconfig` (git ignores it).
2. Set `DEVELOPMENT_TEAM` and a `BUNDLE_PREFIX` of your own. The watch app uses the same prefix, so both stay matched.
3. Run `xcodegen generate`, choose your device and run. On the iPhone enable Settings › Privacy & Security › Developer Mode.

With a free account, apps expire after 7 days. An unsigned Mac build changes identity each time it is built, so macOS may ask again for access to its Keychain item.

## Connect to the server

Enter the address on first launch and press **Test Connection**. Nothing is saved until the server answers.

- **At home:** `192.168.1.50`, `nas.local:8096`... Without a scheme, local addresses use `http`, and port 8096 is tried first. iOS asks for permission to use the local network: without it the server looks unreachable (Settings › Privacy & Security › Local Network).
- **From outside:** use `https` with a valid certificate, for example behind the reverse proxy described in the main README. The system blocks plain `http` to public addresses. Private ranges and Tailscale addresses (100.64.0.0/10) are allowed. The app learns the Tailscale address of the server when it connects at home, and uses it when the one of home doesn't answer. See *With Tailscale* in the main README.
- **Fallback:** a second address for the same server. The app tries both and prefers the first.

You can save several servers and switch between them in Settings. The password isn't stored; the session is, only in the Keychain, and is sent only to the server's own address.

The setup screen also lists servers announced with Bonjour. The backend doesn't announce itself; on Linux, an Avahi service of type `_media-server._tcp` on port 8096 is enough.

## Code

`Packages/` is one Swift package with a library per concern:

| Module | Contents |
| --- | --- |
| `CoreModels` | Types of the API, photo timeline layout, messages with the watch |
| `ServerConfig` | Address normalization, profiles, Keychain, choice of address, discovery |
| `APIClient` | Requests, retries, fallback, live events, chunked uploads |
| `ImagePipeline` | Downsampling, memory and disk caches, shared requests, color palettes |
| `OfflineStore` | SwiftData store, downloads, progress sync queue, photo backup |
| `MediaEngine` | Music queue and player, video sessions, lyrics, subtitles, slideshow, conversion for the watch |
| `DesignSystem` | Theme and shared controls |
| `WidgetData` | What the app and its widgets share |

`App/Shared` has the state (`AppModel`) and the screens of iOS, macOS and tvOS. Each platform folder has its entry point and navigation. `App/Widgets` has the widgets of the iPhone and iPad, and `App/WidgetShared` what their buttons do.

## Offline

**iPhone, iPad and Mac.** Files go to Application Support, out of backups.

- Songs, photos and videos the device can play are downloaded as they are by a background `URLSession`, which continues with the app closed. They can be paused, resumed and retried.
- Other videos (some MKV files, for example) must be converted by the server while they download. The server only offers temporary live playlists for that, which `AVAssetDownloadURLSession` can't store, so the app saves the segments itself and plays them through a server that only listens on the device. **These downloads need the app open.** iOS gives it a short time in the background; after that they continue when you return.
- Pages you have opened stay readable offline. Offline Mode makes no requests at all, and the app also changes to saved content by itself when the server doesn't answer.
- Positions and watched marks made offline are queued, one per file. When the server returns, a change is sent if nothing changed there. If something did, the newest wins when the server gives its time; otherwise the furthest position is kept.

**Apple Watch.** The watch shows the whole library by itself: the iPhone app gives it the addresses of the server and the session, which it keeps in its Keychain, so open that app once after installing or changing servers. *Use the Server from the Watch*, in Watch Sync, turns it off. It also works without an iPhone: *Connect to Server*, or *Server › Connect without iPhone*, asks for the address and the password, and that server goes before the one of the iPhone. The watch then needs Wi-Fi or its own mobile connection. Away from home it needs an address with `https` that anyone can reach, such as a proxy or Tailscale Funnel (`REMOTE_URL`), because there is no Tailscale for the watch. Songs arrive in pieces, as AAC at 128 kbps, and videos are converted to a small size, both by the server. With a server from before this, songs are downloaded whole before they sound, and pictures aren't seen: watchOS can't read WebP, so the watch asks for `?format=jpeg`.

Sending files is only needed to have them without a connection. The iPhone prepares each file and sends it with WatchConnectivity. Lossless songs and those above 192 kbps are converted to AAC at 128–160 kbps. The iPhone keeps the list of what the watch should have, the watch reports what it really has, and anything missing is sent again. With the server in reach, the watch also downloads them by itself.

**Apple TV.** tvOS may delete the files of an app at any time, so there are no downloads: only a cache of images (300 MB) and pages, which the app explains in its settings.

## Rotating photos and videos

The rotate button of the photo viewer and of the video player turns a quarter to the right each time. The server saves it for every device; the file itself never changes. It needs a server with this feature: an older one shows a message and the picture goes back. It can't be changed offline.

## My List, memories, map, duplicates and links

They need a server with migration 0007. With an older one the app hides them or says that the server needs an update.

- **My List:** the bookmark in the page of a movie or show, on every platform. The list is on Home and is the same on the web.
- **On This Day:** a row on Home with the photos of today's date in earlier years, by the calendar of the device.
- **Map** and **Duplicates** (iPhone, iPad and Mac): in the *Collections* menu of Photos, or in the sidebar. The map is Apple's, which sees the area on screen but not the photos. Deleting copies needs `PHOTOS_MODE=rw` on the server.
- **Share Link…** (iPhone, iPad and Mac): in the menu of an album. If the server has a second address, the link uses the public one unless you change it.

## Editing details

*Edit Details…*, on iPhone, iPad and Mac, is in the menu of songs, albums, photos, movies, shows, episodes and files. It changes their texts, date or place, and the name of their files. The fields come from the server (`GET /api/metadata/…`), so it needs one with migration 0003.

## Repeated and unrecognized videos

On iPhone, iPad and Mac, in the *More* menu of Movies, TV Shows and Documentaries:

- **Duplicates:** films and episodes with several files. Tap the one to keep; the others go to the trash of the server, which needs `MEDIA_MODE=rw`.
- **Unrecognized:** tap one to look for it in TMDB. Hold it, or swipe, to edit its details or to leave it as it is.

## Trash, subtitles, intros and play history

They need a server with migration 0008. With an older one, deleting is permanent, as the app warns, and the rest isn't shown.

- **Trash** (iPhone, iPad and Mac): what is deleted can be put back for 30 days.
- **Subtitles:** if the server has an OpenSubtitles account, they are looked for when a video has none in your language. *Find More…*, in the subtitles menu of the player, shows the others.
- **Skip Intro:** a button that appears during the opening of an episode, once the server has found it.
- **Made for You** and **Recently Played** come from the history of the server, the same on every device. What you play without a connection is sent when it returns. The history that each device already had is sent once.
- **Live Photos** move when you hold the picture or press *LIVE*.

## Favorite songs

The heart in the lists of songs and in every player, the Apple Watch and CarPlay included, adds the song to the playlist *Favorites* of the server. It is also in the menu of each song, album and playlist; on the Apple TV the lists only have it there. With an older server it says that it needs an update.

## Radio

*Radio*, in Music, has live stations from the internet, on every platform and in CarPlay. When you add or edit one you can choose its image, from Photos or from Files; without one, its name is drawn. The Apple Watch only shows the one that plays on the iPhone.

- They sound directly from the station, so they work without your server too. Pausing leaves the station, and playing joins it where it is by then.
- The song on air is shown if the station tells it. After losing the connection, as in a tunnel, the app tries again for about a minute.
- *Add Station*, and *Edit* or *Remove* when holding one, change the list of the server, the same for every device. They need a server with migration 0009. With an older one the app shows the list it brings. On Apple TV the list can't be changed.

## Uploading files

On iPhone, iPad and Mac: *Upload* in the *More* tab of the iPhone, in the menus of Movies, TV Shows, Documentaries and Photos, in Files, and in the *File* menu of the Mac (⌘U).

- Choose from Photos, from Files or a whole folder. On the Mac they can also be dropped on the window. For videos, check the title, year, season and episode that the server proposes. Changing the title or year of an episode changes the other episodes of the same show too.
- Photos are sent as they are, without converting them. What the server already has is skipped, and nothing is replaced.
- Keep the app open until it finishes; the screen stays on meanwhile.
- The server must have `/api/uploads`; with an older one the app says that it needs an update. It must also be able to write in the folder, as for deleting.

## Deleting photos and videos

On iPhone, iPad and Mac. Everything goes to the trash of the server for 30 days, and the app always asks first.

- **Photos and their videos:** the trash button of the viewer, *Delete…* when holding one in the grid, or *Select* for several. A Live Photo goes with its clip.
- **Movies and shows:** the *More* menu of their page deletes all the files, or a season. Hold an episode to delete only that one.
- The server must have `POST /api/files/delete`; with an older one the app says that it needs an update. It must also be able to write in the folder: with Docker, `PHOTOS_MODE=rw` for photos or `MEDIA_MODE=rw` for everything.
- What was downloaded to the device stays there until you remove it in Downloads.

## Widgets

For the Home Screen of the iPhone and iPad. Hold the Home Screen, then *Edit* › *Add Widget* › *Streaming Media*.

- **Retro Player:** a player from the nineties. Its buttons work, a tap on the bar moves the song, and the larger sizes have the playlist, where a tap plays a song.
- **Music:** the cover from edge to edge over its own colors, with the buttons. The larger sizes also have the next songs, where a tap plays one.
- **Now Playing**, also for the Lock Screen. With the app closed, the three players go on with the last song where it was, or with the last radio station.
- **Continue Watching**, also for the Lock Screen, **On This Day**, **Rotating Photos** and **Recently Added**.

With iOS 27 or later, all of them also have an extra large portrait size, which takes most of a page of the iPhone.

The app leaves what they show in an App Group, `group.` and the bundle identifier, without the session of the server. So they change when the app is opened or plays music, and signing out empties them. The memories of the next seven days are left in advance. The bars of the Retro Player are drawn at random: iOS doesn't let widgets listen to the sound or move all the time, so they and the position of the song change every ten seconds or more. The time does move, and so does all of Now Playing.

## Photo backup

Settings › Photo Backup copies the photos and videos of the iPhone or iPad to the server. It is off until you turn it on. You choose or create the folder first, and nothing is copied until then; folders outside photo libraries don't appear in Photos. Folders by year and month are optional.

- One way: nothing is deleted on either side.
- Photos that are already in that folder are skipped: those with the same name and the same date or size. A different photo with the same name is copied with a number. *Replace Existing Photos* (off by default) replaces a file with the same name instead, whoever put it there; two photos of the device never replace each other.
- Photos edited on the device are copied as edited. Later edits are only sent with replacement on; the copy keeps its favorites and albums. If the format changes (HEIC to JPG), the copy is renamed. Photos that are only in iCloud are downloaded for the copy.
- *Include the Motion of Live Photos* (on by default) also copies their clip, next to the photo and with the same name. Turning it on adds the clips of the photos already copied.
- Each device remembers what it sent, so photos deleted from the server aren't sent again unless you ask for it with *Check All Photos Again*. After reinstalling, it recognises what is already there by name and size (or name and date without replacement).
- It runs while the app is open and for a short time after leaving it. iOS also lets it run now and then in the background, usually while charging, but decides when. Keep the app open for the first copy.
- The server must be able to write in the photo folder. With Docker that is `PHOTOS_MODE=rw`. The folder picker marks with a lock the folders it can only read.

## Known limits

- The rotation of a video isn't shown in Picture in Picture or on an external AirPlay screen.
- Photo backup copies only the chosen photo of a burst, and no hidden or shared-album items.

- Lyrics come from the tags of each song (LRC or plain text). The API has no lyrics.
- Text subtitles are drawn by the app, so they don't appear in Picture in Picture or on an external AirPlay screen.
- The volume slider and the Digital Crown remote change the volume of the player, not the system's. iOS doesn't let apps set the latter.
- The watch remote controls the iPhone app only. WatchConnectivity can't reach a Mac or an iPad.
- The Files screen uploads files, not whole folders. *Upload* takes both.

## Profiling

Profile a Release build on a real device (Product › Profile): the simulator uses the Mac's processor.

- **Time Profiler:** scroll the photo timeline and a long album grid. Decoding must appear in background threads, never under the main thread. If it does, look for an image that skips `ImagePipeline`.
- **SwiftUI:** play a song and look at view updates. Each second only `ClockScrubber` and the lyrics should update. A screen that updates with them is reading `PlaybackClock` directly.
- **Core Animation / Hitches:** check scrolling and the opening of the player. `AmbientBackdrop` draws gradients at 15 frames per second and stops off screen, in the background, with Reduce Motion and in Low Power Mode.
- **Allocations / Leaks:** scroll thousands of photos and mark generations. Decoded images must stay around the memory limit of the pipeline. Open and close videos and check that `VideoSession` is freed.
- **Network:** scrolling fast must cancel requests of cells that left the screen.
