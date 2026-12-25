# MP3 Player for iOS

The iPhone and iPad version of [MP3 Player](https://github.com/Beerndt-huh/mp3player). It shows the same page as
the Android app (`index.html`, from the Android repo as the submodule `vendor/mp3player`). The parts under it are
written in Swift: playback, the library, tags and covers. The plan: `vendor/mp3player/docs/IOS_PORT_PLAN.md`. The
contract between the page and the app: `vendor/mp3player/docs/BRIDGE.md`.

Work in progress: phases 1 (import, browse, play in the background), 2 (the audio engine: gapless, speed,
equalizer, crossfade, normalisation, skip silence, A–B repeat, sleep timer) and 3 (online tags, covers and lyrics,
listening stats and the year in review, scrobbling, release alerts, music folders, playlist export and import, backup
and restore compatible with the Android app, crash reports), the downloader (yt-dlp in an embedded Python, MP3s
made with LAME), 4 (widgets, quick actions, haptics) and 5 without CarPlay (Siri, the sleep timer in Control
Center). Since then: your own covers for albums, songs and playlists, picked from the photo library.

## Screenshots

| Songs | Now playing | Albums | Artists |
|---|---|---|---|
| ![](docs/screenshots/1-songs.jpg) | ![](docs/screenshots/2-now-playing.jpg) | ![](docs/screenshots/3-albums.jpg) | ![](docs/screenshots/4-artists.jpg) |

From the iPhone simulator, with the sample songs from the Android repo (`tools/make-test-mp3s.py`). CI takes them
during the smoke test (`MP3PlayerTests/SmokeTests.swift`); every build has fresh ones in its *smoke-screenshots*
artifact.

## Layout

| Path | What |
|---|---|
| `MP3Player/` | The app: web view host and bridge, player (AVAudioEngine), library, covers, import |
| `Widgets/` | The widget extension: player bar, record, Lock Screen |
| `Shared/` | In the app and the widgets: what the widgets show (App Group container) and their buttons (App Intents) |
| `Core/` | Swift package `MP3Core`: the logic ported from the Android app's Java (tags, library, matching, trash …). Foundation only, so it builds and its tests run on Linux too. Porting rules: `Core/PORTING.md` |
| `vendor/mp3player` | The Android repo, pinned (submodule). Only its page is used |
| `vendor/lame`, `LAME/` | LAME 3.100, the MP3 encoder for downloads (LGPL): `scripts/fetch-lame.sh` fetches its source (not committed), `LAME/config.h` is our build setting. The app's source is public, so anyone can rebuild it with another LAME |
| `project.yml` | XcodeGen spec; the Xcode project is generated from it, not committed |

## Building

- **Clone** with the page: `git clone --recurse-submodules …`, or `git submodule update --init` afterwards.
- **Core on any machine** with Swift 5.9+: `cd Core && swift test`.
- **The app** (macOS with Xcode 16+): `brew install xcodegen && xcodegen generate`, then open `MP3Player.xcodeproj`.
  Run it in the simulator; for your own iPhone, set your team under Signing.
- **CI** (`.github/workflows/build.yml`): Core tests on Linux, then the app built for the simulator on macOS. While
  the Android repo is private, CI needs a secret `SUBMODULE_TOKEN` with read access to it.

**Updating the page** from the Android repo:
`git -C vendor/mp3player fetch && git -C vendor/mp3player checkout <commit>`, then commit `vendor/mp3player`.

## Adding songs

**Import MP3 files** (the ＋ button) opens the Files picker. You can also choose "Open in MP3 Player" from another
app, or copy MP3s into *On My iPhone → MP3 Player → Music* with the Files app or with Finder on a Mac (iTunes on
Windows).

## Installing with SideStore

Add the source `https://github.com/Beerndt-huh/mp3player-ios/releases/download/sidestore/source.json` in SideStore →
Sources. Each release (a `v*` tag) builds the .ipa and updates the source.

**Widgets** are an app extension. With a free Apple ID that costs one more app ID (10 a week); SideStore asks
whether to keep the extension when it installs the app. The app and its widgets share an App Group, which SideStore
renames for your Apple ID (the app finds the new name in its Info.plist, `ALTAppGroups`). If the widgets only say
*Open MP3 Player*, the app was installed without the group: reinstall it and keep the extension.

**Quick actions**: long-press the app icon for *Shuffle all*, *Favourites*, *Continue* and *Search*.

**Siri** (App Shortcuts, no Siri entitlement needed): *Play music in MP3 Player*, *Play Neon Hearts in MP3 Player*
(any artist), *Play the album Road Trip in MP3 Player*, *Play my favourites in MP3 Player*, *Find a song in MP3
Player* (Siri asks what), *Start a sleep timer in MP3 Player*. They are also actions in the Shortcuts app. Siri
learns the artist and album names when the app goes to the background.

**Control Center** (iOS 18): *Sleep timer* turns a 30-minute timer on or off.

**CarPlay** is not possible with SideStore: it needs an entitlement that Apple only grants to paid developer
accounts on request, and a free Apple ID cannot sign it.
