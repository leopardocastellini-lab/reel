# Decisions

Researched on 25 December 2026 against the sources linked below.

## 1. Architecture: native app, no server

| | A. Native SwiftUI | B. Web app on the Pi | C. Capacitor | D. Pi + VLC or Infuse |
|---|---|---|---|---|
| Films physically on the iPad | Yes | Browser storage iOS may clear | Yes, with native plugins | Yes, in the other app |
| Downloads with the screen locked | Yes, run by iOS | No: Safari has no Background Fetch | Only with a native plugin | Not verified |
| 1–50 GB files | Streamed to disk | Quota and memory limits | As A, through plugins | Depends on the player |
| MKV, HEVC, AC3, subtitles | VLCKit | Not in Safari | Native plugin needed | Yes |
| Share sheet | Own extension | Shortcut only | Native extension needed | Shortcut only |
| Build without a Mac | GitHub's Mac runners | Not needed | Same as A | Not needed |
| Installation | Free Apple ID, renewed every 7 days | None | Same as A | App Store |
| Knows what is downloaded | Yes | No | Yes | No |

**A is the only option that meets the first priority, reliable offline files.** C would need the same native parts plus a web layer. B cannot guarantee storage or background transfers. D was dismissed because the library could not see files inside another app. **That was too quick, see decision 11.**

The price of A is the 7-day signature of free Apple IDs. The videos stay in the Files app, so another player should be able to open them if the signature has run out.

Sources: [background URLSession](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/background(withidentifier:)), [Background Fetch support](https://github.com/mdn/browser-compat-data/blob/main/api/BackgroundFetchManager.json), [WebKit storage policy](https://webkit.org/blog/14403/updates-to-storage-policy/).

## 2. Built by GitHub Actions in a public repository
Standard runners are [free for public repositories](https://docs.github.com/en/billing/concepts/product-billing/github-actions). The repository contains no tokens, links or personal library data.

## 3. No Raspberry Pi
Nothing Reel needs would be better on a server, and a server would be one more thing that can be unreachable. The existing server is not touched.

## 4. What Stremio really hands over
From the [Stremio source code](https://github.com/Stremio/stremio-core/blob/development/src/deep_links/mod.rs): *Copy Stream Link* yields the stream address, for Torrentio a `/resolve/realdebrid/…` address. Stremio Web's own share dialog only shares the title page. With an external player selected, the stream address is passed inside that player's URL scheme. Reel accepts all of these, and registers `open-vidhub` so that Stremio's external player setting works as a one-tap import.

## 5. Ranges instead of iOS resume data
See ARCHITECTURE.md. It costs writing each byte twice, never two full copies.

## 6. VLCKit 3.7.5 and AVFoundation
VLCKit 3.7.5 is VideoLAN's current stable build (LGPL 2.1, dynamically linked). VLCKit 4 adds Picture in Picture but is only published as development snapshots. AVFoundation covers Picture in Picture for MP4 and MOV. To be revisited when VLCKit 4 is stable.

## 7. TMDB with a keyless fallback
TMDB requires a personal key. So that artwork works at once, Reel falls back to Cinemeta, Stremio's public catalogue, in English only.

## 8. SQLite without a library, XcodeGen for the project file
One small wrapper instead of a dependency. The Xcode project is generated, so it can be changed without a Mac.

## 9. Links in Shortcuts
The Shortcuts action comes with the app. A ready-made `.shortcut` file would have to be signed on a Mac with an iCloud account, so INSTALLATION.md describes the two steps instead.

## 10. Installation through AltStore Classic
First planned with SideStore. Its helper app LocalDevVPN is [no longer in the App Store](https://github.com/jkcoxson/LocalDevVPN/issues/41). AltStore Classic needs no VPN, is [made for Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) and renews apps over Wi-Fi while AltServer runs on the PC. The release also contains a source file that both can read.

## 11. Without an app of our own (open)
Checked on 25 December 2026, after Apple began rejecting sign-ins from all sideloading tools. App Store apps need no signing and no weekly renewal.

| | Infuse + a shortcut | Jellyfin on the Pi + Streamyfin |
|---|---|---|
| How a film gets in | A shortcut passes the Stremio link to Infuse, which [saves and downloads it](https://support.firecore.com/hc/en-us/articles/215090997-API-for-Third-Party-Apps-Services) | A small service on the Pi fetches it into Jellyfin, then Streamyfin downloads it to the iPad |
| Posters, series, search | Done by Infuse | Done by Jellyfin |
| Server | None | Needed for adding films, not for watching |
| Cost | Free version, some formats need Pro (1.99 EUR a month, 19.99 a year or 99.99 once in Italy) | Free |
| Weak points | Unclear whether downloads continue with the screen locked. No renewal of expired links | Every film is downloaded twice. Unfinished downloads are [lost when the app closes](https://github.com/streamyfin/streamyfin/issues/1701) |

Neither has been tried on the iPad yet.
