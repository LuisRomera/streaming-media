# Streaming Media for Android

For phones, tablets and televisions with Android 8 or later. In Kotlin with Compose, and Media3
(ExoPlayer) to play. It uses the same server as the web page.

- Films, shows and documentaries: resume, qualities, audio, subtitles, skip openings, picture in picture.
- Music in the background, with controls in the notification, the lock screen, a widget and Android Auto.
- Photos and videos by date, favorites and albums.
- Copies the photos of the phone to the server. Uploads any file, also from *Share* in other applications.
- Downloads to watch and listen without a connection.
- Uses another address [away from home](../README.md#with-tailscale), such as the one of Tailscale.
- Connects Tailscale and chooses its exit node, in *More > VPN*.

The file manager, duplicates, the map, the settings of the server and editing details are in the web
page: *More > Open the web page*.

## Install

Download [Streaming-Media-Android.apk](https://github.com/LuisRomera/streaming-media/releases/latest/download/Streaming-Media-Android.apk)
in the phone and open it. Android asks to allow installing applications from there.
With a cable or the network, and *USB debugging* on: `adb install Streaming-Media-Android.apk`.

In a **television** with Android TV or Google TV it is the same `.apk`. There it opens the interface for
the remote control, the one that `tv/` makes and the server gives in `/tv/`.

## Build

It needs JDK 17 and the Android SDK, with its folder in `ANDROID_HOME` or in `local.properties`
(`sdk.dir=…`).

```sh
cd android
./gradlew :app:testDebugUnitTest :app:lintDebug
./gradlew :app:assembleRelease      # app/build/outputs/apk/release/app-release.apk
```

Android only updates an application with another signed with **the same key**. Without a key of your own
it uses the one that the SDK makes in each computer, so an `.apk` from another computer, or from
**Actions** in GitHub, doesn't install over it: the application has to be removed before, and its downloads are lost. To have
your own, make it once and keep a copy:

```sh
keytool -genkeypair -keystore my.jks -alias streaming -keyalg RSA -keysize 4096 -validity 10000
```

And write `signing.properties` in this folder. Git ignores both files:

```properties
storeFile=my.jks
storePassword=…
keyAlias=streaming
keyPassword=…
```

### For a release

The key isn't in GitHub, so the `.apk` of a release is made in the computer that has it. It is left, alone, in
the branch `signed-apk`, with the name `app-release.apk`, before pushing the tag. The workflow checks its version
and its signature, and publishes it; then the branch can be deleted. `versionCode` must go up each time.

## Inside

| Folder | |
| --- | --- |
| `core/` | Address, session, requests, cache of answers |
| `play/` | Video, music and its service, what was played |
| `offline/` | Downloads, copy of the photos, uploads, pending progress |
| `ui/` | Screens for phone and tablet |
| `tv/` | Television: a web view that turns the remote into the keys that `tv/` knows |
| `widget/` | The one of music |

`Session.using` is the address that works now, and `Server.owns` says which ones may receive the session:
never send it to any other place, such as a radio station.
