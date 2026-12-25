# Reel

> **Paused.** Infuse with a small shortcut may cover the same need without installing an app of our own. See [INFUSE.md](INFUSE.md) and [PROGRESS.md](PROGRESS.md).

A personal, offline library for films and series on iPad and iPhone. Share a stream link from Stremio, choose **Download Now** or **Add to Library**, and watch later without internet.

- Files are stored **on the device**. No server is involved, and no Raspberry Pi is needed.
- Native SwiftUI app, iPadOS / iOS 17 or later.
- Plays MKV, MP4, MOV, HEVC, AC3 and E-AC3 with several audio tracks and subtitles.
- Free to install from Windows with a normal Apple ID. See [INSTALLATION.md](INSTALLATION.md).

Reel does not search for content. It only handles links you give it, and is meant for media you may access and download.

| Document | Content |
|---|---|
| [INSTALLATION.md](INSTALLATION.md) | Installing from Windows, Stremio setup, Shortcuts, troubleshooting |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the app works |
| [DECISIONS.md](DECISIONS.md) | Options compared, and why this one |
| [TESTING.md](TESTING.md) | What is tested, results, what still needs a real iPad |
| [KNOWN_ISSUES.md](KNOWN_ISSUES.md) | Limits you should know about |
| [PLAN.md](PLAN.md) / [PROGRESS.md](PROGRESS.md) | Phases and current state |

## Building

The app is compiled by GitHub Actions on every push; the unsigned `Reel.ipa` is attached to the run and to each release. On a Mac: `Scripts/fetch-vlckit.sh && xcodegen && Scripts/package-ipa.sh`.

Core logic can be tested without a Mac, on Linux or WSL with Swift 6: `swift test --package-path ReelCore --parallel`.

## Credits

This product uses the TMDB API but is not endorsed or certified by TMDB. Playback uses VLCKit by VideoLAN (LGPL 2.1).
