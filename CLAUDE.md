# Working on Reel

Native SwiftUI app for iPad and iPhone. No Mac is available: core logic is tested in WSL, the app is compiled and tested on GitHub's macOS runners.

## Commands
- Core tests in WSL: `swift test --package-path ReelCore --parallel` (Swift 6.4.4 in `~/.local/share/swift-6.4.4/usr/bin`). Copy the sources to the Linux file system first; `/mnt/c` is slow.
- Syntax check of app code without an SDK: `swiftc -frontend -parse File.swift`
- App: push to `main`, then read the *Build* workflow. Screenshots and logs are in its artifacts.
- Release: push a tag `v1.2.3`. The workflow attaches `Reel.ipa`.

## Rules
- Priorities: offline downloads and playback, then sharing, then data integrity and security, then everything else.
- Addresses and tokens belong in the Keychain. Never in SQLite, logs, errors or the interface. `testSecretsNeverReachTheDatabase` and `testRedaction` guard this.
- Never put real links, tokens or library data in tests, issues or commits. Use `Scripts/test_server.py`.
- Views call `AppModel`. Only `LibraryStore` writes SQL, only `DownloadCoordinator` changes downloads.
- An item is "downloaded" only through `DownloadCoordinator.finalize`, after `Reconciler.check`.
- Changing the schema means appending to `LibraryStore.migrations`, never editing an existing entry.
- Reel never adds to or deletes from Real-Debrid, and has no search for sources.
- Visible text is English in code, with Italian in `App/Resources/Localizable.xcstrings`.
- Keep DECISIONS.md, PROGRESS.md, TESTING.md and KNOWN_ISSUES.md current.
