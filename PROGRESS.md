# Progress

**25 December 2026**
- Research finished, architecture chosen.
- `ReelCore` complete, tests pass on Linux.
- App compiles. First full run in the iPad simulator: 3 of 5 end-to-end tests passed (offline MP4, download surviving termination, unusable links). Offline playback of an MKV with HEVC, AC-3 and subtitles was also seen working.
- The other two stopped on mistakes in the tests. Those are corrected in `2353d9a`, which has **not been run yet**.
- Apple rejects many sign-ins from sideloading tools, so the app could not be installed anyway.

## Paused on 25 December 2026

The user is trying [Infuse with a shortcut](INFUSE.md) instead, see decision 11. To resume:

1. Run the *Build* workflow on `main`. It includes the corrected tests and a new test of the share sheet from Safari.
2. Check whether the sidebar's *Downloads* opens from a series page. One tap had no effect in the first run.
3. When everything passes, push the tag `v1.0.0` to publish `Reel.ipa`.
