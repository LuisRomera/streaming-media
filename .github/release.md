Your own films, TV shows, documentaries, music and photos, on all your devices, from a server at home.

[What it is, how it works and how to install it](https://github.com/LuisRomera/streaming-media#readme)

| Device | File |
| --- | --- |
| Windows 10 or 11 | `Streaming-Media-Windows.exe` |
| Mac with an Apple processor (M1 or later) | `Streaming-Media-macOS-Apple-Silicon.dmg` |
| Mac with an Intel processor | `Streaming-Media-macOS-Intel.dmg` |
| Ubuntu, Debian, Mint | `Streaming-Media-Linux-x64.deb`, or `…-ARM64.deb` |
| Fedora, openSUSE | `Streaming-Media-Linux-x64.rpm`, or `…-ARM64.rpm` |
| Other Linux | `Streaming-Media-Linux-x64.AppImage` |
| Android 8 or later: phone, tablet, television | `Streaming-Media-Android.apk` |
| LG television, 2020 or later | `Streaming-Media-LG.ipk`, with [these steps](https://github.com/LuisRomera/streaming-media/blob/main/tv/README.md#lg) |
| Samsung television, 2020 or later | `Streaming-Media-Samsung-unsigned.wgt`, which has to be [signed with your certificate](https://github.com/LuisRomera/streaming-media/blob/main/tv/README.md#samsung) |

- The application for Windows, macOS and Linux can **be the server**, or connect to another one.
- For a NAS, the server also works [with Docker](https://github.com/LuisRomera/streaming-media#b-with-docker).
- Any television or phone can also use the web page of the server, without installing anything.
- The installers aren't signed with a paid certificate, so Windows and macOS show
  [a warning](https://github.com/LuisRomera/streaming-media/blob/main/desktop/README.md#the-warnings-when-installing).
- For iPhone, iPad, Apple TV and Apple Watch there is no file: Apple doesn't allow it. They are
  [built with Xcode](https://github.com/LuisRomera/streaming-media/blob/main/apple/README.md#build).
- `SHA256SUMS.txt` is to check the downloads.

They come with [FFmpeg](https://ffmpeg.org), which is free software under the GPL version 3 or later.
