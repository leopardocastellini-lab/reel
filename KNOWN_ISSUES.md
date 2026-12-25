# Known limits

**Set by Apple**
- A free Apple ID signs for 7 days. Without a refresh Reel does not open, though its files stay.
- At most 3 sideloaded apps, and 10 new app identifiers a week. Reel uses 2 identifiers.
- Closing Reel in the app switcher stops its downloads until it is opened again. Locking the screen or switching apps does not.
- iOS decides when it wakes Reel to finish a download. Very large files may show "ready" only after Reel is opened.
- Downloads started while Reel is in the background may be delayed, so the queue is handed over when you leave the app.

**Installation**
- AltStore needs your PC at least once every 7 days, on the same Wi-Fi or by cable.
- Since about 22 December 2026 Apple rejects many sign-ins from all sideloading tools (*Invalid anisette data*, *-29004*). iloader works for many people after resetting its anisette state. See INSTALLATION.md.
- Apple changes its servers often. AltStore, SideStore and iloader all had sign-in errors in autumn 2026 that were fixed by updates, so keep them current.
- LocalDevVPN, which SideStore used, had been removed from the App Store in all countries by December 2026.

**Sources**
- Real-Debrid file names, limits and availability are outside Reel's control. If a file is gone from the service and from your account, the source must be replaced.
- Torrents, magnet links, live streams and archives are not supported.
- Requesting a resolver link runs the add-on exactly as pressing Play in Stremio does. Torrentio may add the item to your Real-Debrid account in the process. Reel itself never adds or deletes anything there.

**Playback**
- Picture in Picture works for MP4 and MOV, not for files played by VLC (MKV above all).
- HDR and Dolby Vision in MKV depend on VLC and may look different than in Infuse.
- External subtitles always use VLC.

**Library**
- Deleting the app deletes library, history and films. There is no export yet.
- Italian descriptions need a TMDB key.
- iPad and iPhone keep separate libraries.
