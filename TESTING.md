# Testing

## How

| Level | Where | What |
|---|---|---|
| Core, 71 tests | WSL or any Mac: `swift test --package-path ReelCore --parallel` | Links, filenames, Real-Debrid, resolving, database, downloads, files |
| End to end, 6 tests | iPad simulator on GitHub | The real app against `Scripts/test_server.py`, with screenshots |

`Scripts/test_server.py` imitates a debrid service and its failures: redirects, expired links, error pages, dropped connections, rate limits, servers without ranges, files that change. All data is synthetic. No real account or link is used anywhere.

The download tests were checked by breaking the code on purpose in seven ways (wrong offset, no renewal, mixed files, late data, leaked header, unnoticed placeholder, blocking queue). Each one is caught.

## Requirements and tests

| Requirement | Covered by |
|---|---|
| Valid and invalid URLs | `LinkTests`, `testUnusableLinksAreExplained` |
| Resolver redirects | `testResolverLinkThroughRedirect`, `testRedirectsAreValidated` |
| Invalid and expired credentials | `testErrorCodes`, `testSeriesTokenAndSections` |
| Expired download links | `testExpiredLinkIsRenewedMidDownload`, `testRegenerationFallsBackToFilesInTheAccount` |
| Duplicates | `testDuplicates`, `testSeriesTokenAndSections` |
| Several files | `testMultipleFilesAskInsteadOfGuessing` |
| Wrong metadata, no provider | `testCorrectingIdentification`, `testFallsBackToCinemetaAndSurvivesOutage` |
| Interrupted downloads | `testInterruptedConnectionsRecover` |
| No resume support | `testServerWithoutRangeSupport` |
| Not enough space | `testNotEnoughSpace` |
| App terminated | `testRestartContinuesWhereItStopped`, `testDownloadSurvivesTermination` |
| Missing or damaged files | `testReconcileFindsMissingAndDamagedFiles` |
| Offline playback | `testCompleteWorkflow`, `testMP4PlaysOffline` |
| Removing a download keeps the entry | `testRemovingDownloadKeepsLibraryEntry`, `testCompleteWorkflow` |
| Seasons and episodes | `testEpisodesAreGroupedByShow`, `testSeriesTokenAndSections` |
| Redaction, no secrets in the database | `testRedaction`, `testSecretsNeverReachTheDatabase` |
| Large files | `testLargeFileUsesLittleMemory` (700 MB, memory growth limited to 200 MB), `testPlanMath` up to 120 GB |

## Results

| Date | Core on Linux | Core on macOS | End to end, simulator |
|---|---|---|---|
| 25 Dec 2026 | 71 of 71 passed | passed at `b188c9c` | 3 of 5 passed at `0e2a7b1`; the corrected tests have not been run |

## Needs a real iPad

A simulator cannot show these. They have **not** been tested:

1. Installing with AltStore, and refreshing after 7 days
2. "Add to Reel" in the share sheet of the installed Stremio app, and the Shortcuts action
3. The VidHub setting in Stremio opening Reel
4. A real Real-Debrid account and a real Torrentio link
5. A download of several gigabytes with the screen locked
6. Hardware decoding, heat and battery use with 4K HEVC, HDR and Dolby Vision
7. Airplane mode on the device
8. Opening the videos from the Files app after the signature has run out
