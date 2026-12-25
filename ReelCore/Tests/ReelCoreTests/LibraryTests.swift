import XCTest
@testable import ReelCore

final class LibraryTests: XCTestCase {
    private var store: LibraryStore!
    private var folder: URL!

    override func setUpWithError() throws {
        folder = temporaryFolder()
        store = try LibraryStore(path: folder.appendingPathComponent("db.sqlite").path)
    }
    override func tearDown() { store = nil; try? FileManager.default.removeItem(at: folder) }

    private func draft(_ filename: String, title: String? = nil, tmdb: Int? = nil, identity: String? = nil, size: Int64? = 100) -> ImportDraft {
        let release = ReleaseName.parse(filename)
        var media = MediaTitle(kind: release.isSeries ? .show : .movie, title: title ?? release.title, year: release.year)
        media.tmdbID = tmdb
        if tmdb != nil { media.metadataState = .matched }
        var draft = ImportDraft(title: media, filename: filename, size: size, sourceKind: .resolver, host: "addon.example", identity: identity ?? filename)
        draft.season = release.season
        draft.episode = release.episode
        return draft
    }

    func testRoundTripKeepsEveryField() throws {
        var media = MediaTitle(kind: .movie, title: "L'été «✓»", year: 2020)
        media.genres = ["Drama", "Città"]; media.cast = [CastMember(name: "A", role: nil), CastMember(name: "B", role: "C")]
        media.rating = 7.0; media.runtimeMinutes = 90; media.favorite = true; media.tmdbID = 5; media.addedAt = Date(timeIntervalSince1970: 1_700_000_000.25)
        try store.importMedia(ImportDraft(title: media, filename: "a.mkv", size: 5_000_000_000, sourceKind: .direct, host: "h", identity: nil))
        let item = try XCTUnwrap(store.snapshot().items.first)
        XCTAssertEqual(item.title, media)
        XCTAssertEqual(item.playables.first?.versions.first?.version.size, 5_000_000_000)
    }

    func testEpisodesAreGroupedByShow() throws {
        for name in ["Example.Series.S02E01.mkv", "example series S01E10.mkv", "Example.Series.S01E02.1080p.mkv"] { try store.importMedia(draft(name)) }
        let items = try store.snapshot().items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].seasons, [1, 2])
        XCTAssertEqual(items[0].playables.map(\.playable.episodeCode), ["S01E02", "S01E10", "S02E01"])
        XCTAssertEqual(items[0].following(items[0].playables[1].id)?.playable.season, 2)
    }

    func testDuplicates() throws {
        let first = try store.importMedia(draft("Example.Movie.2025.1080p.mkv", identity: "one"))
        XCTAssertEqual(try store.findDuplicate(of: draft("Example.Movie.2025.1080p.mkv", identity: "one")), .sameFile(versionID: first.versionID))
        XCTAssertEqual(try store.findDuplicate(of: draft("Example.Movie.2025.1080p.mkv", identity: "other link")), .sameFile(versionID: first.versionID))
        XCTAssertEqual(try store.findDuplicate(of: draft("Example.Movie.2025.2160p.mkv")), .sameItem(playableID: first.playableID))
        XCTAssertEqual(try store.findDuplicate(of: draft("Example.Movie.1980.mkv")), .none)
        XCTAssertEqual(try store.findDuplicate(of: draft("Other.Movie.2025.mkv")), .none)
        // Another version joins the same film.
        try store.importMedia(draft("Example.Movie.2025.2160p.mkv"))
        let items = try store.snapshot().items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].playables[0].versions.map(\.version.resolution), ["1080p", "2160p"])
    }

    func testSameNameDifferentWork() throws {
        try store.importMedia(draft("Dune.1984.mkv", tmdb: 1))
        try store.importMedia(draft("Dune.2021.mkv", tmdb: 2))
        XCTAssertEqual(try store.snapshot().items.count, 2)
    }

    func testReplacingSourceKeepsHistoryAndCollections() throws {
        let result = try store.importMedia(draft("Example.Movie.2025.1080p.mkv"))
        let collection = MediaCollection(name: "Plane journey")
        try store.save(collection)
        try store.add(titleIDs: [result.titleID], to: collection.id)
        try store.recordPlayback(playableID: result.playableID, position: 600, duration: 6000)
        try store.setSourceStatus(.expired, versionID: result.versionID)
        let replaced = try store.importMedia(draft("Example.Movie.2025.2160p.H265.mkv", size: 999), mode: .replaceSource(versionID: result.versionID))
        XCTAssertEqual(replaced.versionID, result.versionID)
        XCTAssertNotEqual(replaced.sourceID, result.sourceID)
        let snapshot = try store.snapshot()
        XCTAssertEqual(snapshot.items[0].playables[0].playable.position, 600)
        XCTAssertEqual(snapshot.items[0].playables[0].versions[0].version.resolution, "2160p")
        XCTAssertEqual(snapshot.items[0].playables[0].status, .saved)
        XCTAssertEqual(snapshot.collections[0].titleIDs, [result.titleID])
    }

    func testRemovingDownloadKeepsLibraryEntry() throws {
        let paths = try ReelPaths(media: folder.appendingPathComponent("media"), support: folder.appendingPathComponent("support"))
        let result = try store.importMedia(draft("Example.Movie.2025.mkv"))
        try store.recordPlayback(playableID: result.playableID, position: 99, duration: 1000)
        let file = LocalFile(versionID: result.versionID, relativePath: "Movies/Example Movie (2025)/Example.Movie.2025.mkv", size: Int64(matroskaHead.count))
        try FileManager.default.createDirectory(at: paths.url(for: file).deletingLastPathComponent(), withIntermediateDirectories: true)
        try matroskaHead.write(to: paths.url(for: file))
        try Data().write(to: paths.url(for: file).deletingPathExtension().appendingPathExtension("it.srt"))
        try store.save(file)
        XCTAssertEqual(try store.snapshot().items[0].playables[0].status, .downloaded)
        XCTAssertEqual(paths.subtitles(for: file).count, 1)
        try paths.delete(file)
        try store.removeFile(versionID: result.versionID)
        let item = try store.snapshot().items[0]
        XCTAssertEqual(item.playables[0].status, .saved)
        XCTAssertEqual(item.playables[0].playable.position, 99)
        XCTAssertNotNil(item.playables[0].versions[0].source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.media.appendingPathComponent("Movies").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.media.path))
    }

    func testDeletionCannotEscapeTheMediaFolder() throws {
        let paths = try ReelPaths(media: folder.appendingPathComponent("media"), support: folder.appendingPathComponent("support"))
        let outside = folder.appendingPathComponent("precious.mkv")
        try matroskaHead.write(to: outside)
        XCTAssertThrowsError(try paths.delete(LocalFile(versionID: "x", relativePath: "../precious.mkv", size: 1)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testReconcileFindsMissingAndDamagedFiles() throws {
        let paths = try ReelPaths(media: folder.appendingPathComponent("media"), support: folder.appendingPathComponent("support"))
        var ids: [String] = []
        for name in ["Good.2020.mkv", "Missing.2020.mkv", "Short.2020.mkv", "Html.2020.mkv"] {
            let id = try store.importMedia(draft(name)).versionID
            ids.append(id)
            var data = matroskaHead
            if name.hasPrefix("Html") { data = Data("<!DOCTYPE html><html><body>".utf8) }
            try store.save(LocalFile(versionID: id, relativePath: name, size: name.hasPrefix("Short") ? 9999 : Int64(data.count)))
            if !name.hasPrefix("Missing") { try data.write(to: paths.media.appendingPathComponent(name)) }
        }
        try Data().write(to: paths.partialFile("orphan"))
        let report = try Reconciler.run(store: store, paths: paths)
        XCTAssertEqual(report.missing, [ids[1]])
        XCTAssertEqual(Set(report.damaged), Set([ids[2], ids[3]]))
        XCTAssertEqual(try store.files().map(\.versionID), [ids[0]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.partialFile("orphan").path))
    }

    func testCorrectingIdentification() throws {
        let wrong = try store.importMedia(draft("Exmaple.Movei.2025.mkv"))
        try store.recordPlayback(playableID: wrong.playableID, position: 50, duration: 100)
        var right = MediaTitle(kind: .movie, title: "Example Movie", year: 2025); right.tmdbID = 7
        let id = try store.reassign(playableID: wrong.playableID, to: right, season: nil, episode: nil)
        var items = try store.snapshot().items
        XCTAssertEqual(items.map(\.title.title), ["Example Movie"])
        XCTAssertEqual(id, wrong.titleID)
        XCTAssertEqual(items[0].playables[0].playable.position, 50)
        XCTAssertEqual(items[0].title.metadataState, .confirmed)
        // A file that was taken for a film but is an episode.
        let show = MediaTitle(kind: .show, title: "Example Series")
        try store.reassign(playableID: wrong.playableID, to: show, season: 1, episode: 3)
        items = try store.snapshot().items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title.kind, .show)
        XCTAssertEqual(items[0].playables[0].playable.episodeCode, "S01E03")
    }

    func testReassignMergesIntoExistingEntry() throws {
        let right = try store.importMedia(draft("Example.Series.S01E01.mkv"))
        let wrong = try store.importMedia(draft("Exmpl.Srs.S01E01.720p.mkv"))
        try store.reassign(playableID: wrong.playableID, to: MediaTitle(kind: .show, title: "Example Series"), season: 1, episode: 1)
        let items = try store.snapshot().items
        XCTAssertEqual(items.map(\.id), [right.titleID])
        XCTAssertEqual(items[0].playables.count, 1)
        XCTAssertEqual(items[0].playables[0].versions.count, 2)
    }

    func testPlaybackMarksWatchedNearTheEnd() throws {
        let id = try store.importMedia(draft("Example.Movie.2025.mkv")).playableID
        try store.recordPlayback(playableID: id, position: 500, duration: 1000)
        XCTAssertTrue(try XCTUnwrap(store.playable(id)).isInProgress)
        try store.recordPlayback(playableID: id, position: 950, duration: 1000)
        XCTAssertEqual(try store.playable(id)?.watched, true)
        XCTAssertEqual(try store.playable(id)?.position, 0)
        try store.recordPlayback(playableID: id, position: .nan, duration: 1000)
        XCTAssertEqual(try store.playable(id)?.watched, true)
        try store.setWatched(false, playableIDs: [id])
        XCTAssertEqual(try store.playable(id)?.watched, false)
    }

    func testRemovalCascades() throws {
        let result = try store.importMedia(draft("Example.Movie.2025.mkv"))
        try store.save(DownloadRecord(versionID: result.versionID))
        let collection = MediaCollection(name: "C"); try store.save(collection); try store.add(titleIDs: [result.titleID], to: collection.id)
        XCTAssertEqual(try store.removeTitle(result.titleID).map(\.id), [result.versionID])
        XCTAssertNil(try store.source(versionID: result.versionID))
        XCTAssertEqual(try store.downloads(), [])
        XCTAssertEqual(try store.snapshot().collections[0].titleIDs, [])
    }

    func testCollectionOrder() throws {
        let ids = try ["A.2020.mkv", "B.2020.mkv", "C.2020.mkv"].map { try store.importMedia(draft($0)).titleID }
        let collection = MediaCollection(name: "London trip"); try store.save(collection)
        try store.add(titleIDs: ids, to: collection.id); try store.add(titleIDs: [ids[0]], to: collection.id)
        try store.reorder(collectionID: collection.id, titleIDs: [ids[2], ids[0], ids[1]])
        XCTAssertEqual(try store.snapshot().collections[0].titleIDs, [ids[2], ids[0], ids[1]])
        try store.remove(titleIDs: [ids[0]], from: collection.id)
        XCTAssertEqual(try store.snapshot().collections[0].titleIDs, [ids[2], ids[1]])
    }

    func testDatabaseSurvivesReopenAndRejectsNewerSchema() throws {
        try store.importMedia(draft("Example.Movie.2025.mkv"))
        store = nil
        store = try LibraryStore(path: folder.appendingPathComponent("db.sqlite").path)
        XCTAssertEqual(try store.snapshot().items.count, 1)
        try store.db.run("PRAGMA user_version = 99")
        store = nil
        XCTAssertThrowsError(try LibraryStore(path: folder.appendingPathComponent("db.sqlite").path))
    }

    func testSecretsNeverReachTheDatabase() throws {
        let marker = "SUPERSECRETKEY"
        let link = try LinkParser.parse("https://addon.example/resolve/realdebrid/\(marker)/\(String(repeating: "a", count: 40))/null/0/Film.2020.mkv")
        guard case .resolver(let info) = link.kind else { return XCTFail() }
        let secret = SourceSecret(url: link.url.absoluteString, resolver: info)
        try store.importMedia(ImportDraft(title: MediaTitle(kind: .movie, title: "Film"), filename: "Film.2020.mkv", size: 1, sourceKind: .resolver, host: Redactor.displayHost(link.url), identity: secret.identity))
        try store.db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            XCTAssertNil(try Data(contentsOf: file).range(of: Data(marker.utf8)), file.lastPathComponent)
        }
    }

    func testQueries() throws {
        let a = try store.importMedia(draft("The.Alpha.2001.1080p.ITA.mkv", size: 10)); _ = try store.importMedia(draft("Beta.1999.2160p.mkv", size: 30)); let c = try store.importMedia(draft("Città.Gamma.S01E01.mkv", size: 20))
        try store.save(LocalFile(versionID: a.versionID, relativePath: "a.mkv", size: 10)); try store.setWatched(true, playableIDs: [c.playableID])
        let items = try store.snapshot().items
        func names(_ change: (inout LibraryQuery) -> Void) -> [String] { var query = LibraryQuery(sort: .title, ascending: true); change(&query); return query.apply(to: items).map(\.title.title) }
        XCTAssertEqual(names { _ in }, ["The Alpha", "Beta", "Città Gamma"])
        XCTAssertEqual(names { $0.sort = .releaseYear }, ["Città Gamma", "Beta", "The Alpha"])
        XCTAssertEqual(names { $0.sort = .fileSize; $0.ascending = false }, ["Beta", "Città Gamma", "The Alpha"])
        XCTAssertEqual(names { $0.kind = .movie }, ["The Alpha", "Beta"])
        XCTAssertEqual(names { $0.statuses = [.downloaded] }, ["The Alpha"])
        XCTAssertEqual(names { $0.statuses = [.notDownloaded, .watched] }, ["Città Gamma"])
        XCTAssertEqual(names { $0.resolution = "2160p" }, ["Beta"])
        XCTAssertEqual(names { $0.language = "it" }, ["The Alpha"])
        XCTAssertEqual(names { $0.search = "CITTA gam" }, ["Città Gamma"])
        XCTAssertEqual(names { $0.search = "zzz" }, [])
    }

    func testPathsAreSafe() {
        var title = MediaTitle(kind: .show, title: "A/B: C?", year: 2020)
        XCTAssertEqual(ReelPaths.relativePath(title: title, playable: Playable(titleID: "t", season: 2, episode: 1), filename: "../x.mkv"), "TV/A B  C  (2020)/Season 02/ x.mkv".replacingOccurrences(of: "/ x", with: "/x"))
        title.customTitle = String(repeating: "è", count: 400)
        XCTAssertLessThanOrEqual(ReelPaths.safe(title.displayTitle).utf8.count, 200)
        XCTAssertEqual(ReelPaths.safe("..."), "Video")
    }
}
