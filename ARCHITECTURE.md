# Architecture

```
Stremio ── share / shortcut / external player ──► Reel (iPad)
                                                   │  ImportSession: parse → identify → resolve
                                                   ▼
        Keychain ◄─ addresses, tokens      LibraryStore (SQLite) ─ titles › playables › versions › source / file / download
                                                   │
                                          DownloadCoordinator ──► background URLSession (run by iOS)
                                                   │
                                    Documents/Movies, Documents/TV ──► player (VLCKit or AVFoundation)
```

There is no backend. Everything needed to browse and play is on the device.

## Modules

- `ReelCore/` — Swift package without UI, builds and is tested on Linux, macOS and iOS.
  - `Links`, `ReleaseName` — what a shared link is, what a filename says. `LinkPolicy` decides which addresses may be contacted.
  - `RealDebrid`, `SourceResolver` — turn a link, or a source saved days ago, into a file that can be downloaded now.
  - `DownloadPlan`, `Transfer`, `DownloadCoordinator` — the download engine.
  - `LibraryStore`, `Models`, `Query`, `Files` — database, sorting and filtering, files on disk, reconciliation.
  - `Metadata` — TMDB, with Cinemeta as a fallback that needs no key.
- `App/` — SwiftUI interface. `AppModel` is the single source of truth; views never touch the database directly.
- `ShareExtension/` — "Add to Reel" in the share sheet. Hands the link to the app through `reel://import`.
- `UITests/` — end-to-end tests in a simulator against `Scripts/test_server.py`.

## Resolving a source

The most durable reference is tried first:

1. Real-Debrid's stable link (`real-debrid.com/d/…`), found in the account's download list when the item was added, is unrestricted again.
2. The original address is requested again. Resolver links redirect to a fresh file.
3. The account's own downloads and finished torrents are searched for the same name, size or hash. Nothing is ever added to or deleted from the account.

Every redirect is followed by hand and checked: HTTPS only, no private addresses, no authorization header outside `api.real-debrid.com`. A target only counts as a video if its first bytes say so. The notice videos Torrentio sends instead of errors are recognised by their path.

## Downloading

A file is split into ranges of 32–256 MB, at most about 200, which are all handed to a **background `URLSession`** at once. iOS runs them in its own process while Reel is suspended or the screen is locked, and starts Reel when all are finished.

- Finished ranges are merged into one sparse file and deleted immediately. At most one range exists twice.
- A range is recorded only after its bytes are on disk. After a crash the plan continues where it was.
- iOS can only resume a normal download if the server sends an ETag or date. Ranges do not depend on that.
- When a link expires, a new one must match size, container, first bytes and a sample of what is already on disk before it is used.
- Every attempt has a generation, so late data from an abandoned attempt is discarded.
- Servers without range support get a single request, and the interface says that it cannot resume.

An item counts as downloaded only once the file has the right size, starts like a video and has been moved to its final place. This is checked again at every launch.

## Storage

| Place | Content | Backed up to iCloud |
|---|---|---|
| `Documents/Movies`, `Documents/TV` | Videos and subtitles, visible in the Files app | No |
| `Application Support/Reel/Library.sqlite` | Library, history, collections. No addresses or tokens | Yes |
| `Application Support/Reel/Partial`, `Staging` | Unfinished downloads | No |
| `Application Support/Reel/Artwork` | Posters and backdrops | No |
| Keychain, this device only | Real-Debrid token, TMDB key, source addresses | No |

## Playback

`EngineChooser` uses AVFoundation for MP4 and MOV that iOS can decode completely (Picture in Picture, HDR, low power use) and VLCKit for everything else. If AVFoundation fails, the same position is opened in VLC. Nothing is transcoded.
