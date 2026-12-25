import Foundation

/// Everything the import screen decided, ready to be written in one step.
public struct ImportDraft: Sendable {
    public var title: MediaTitle
    public var season: Int?
    public var episode: Int?
    public var lastEpisode: Int?
    /// Episode details from the metadata provider, when known.
    public var episodeDetails: EpisodeMetadata?
    public var filename: String
    public var size: Int64?
    public var sourceKind: SourceKind
    public var host: String
    public var identity: String?

    public init(title: MediaTitle, filename: String, size: Int64?, sourceKind: SourceKind, host: String, identity: String?) {
        self.title = title
        self.filename = filename
        self.size = size
        self.sourceKind = sourceKind
        self.host = host
        self.identity = identity
    }
}

public enum DuplicateMatch: Equatable, Sendable {
    case none
    /// Exactly this file is already in the library.
    case sameFile(versionID: String)
    /// The same film or episode is already there, from another file.
    case sameItem(playableID: String)
}

public enum ImportMode: Equatable, Sendable {
    case add
    case replaceSource(versionID: String)
}

public struct ImportResult: Equatable, Sendable {
    public var titleID: String
    public var playableID: String
    public var versionID: String
    public var sourceID: String
}

/// The media database. Sources, versions and files hang off a stable film or
/// episode, so replacing one never touches metadata, history or collections.
public final class LibraryStore: @unchecked Sendable {
    let db: SQLiteDatabase

    public init(path: String) throws {
        db = try SQLiteDatabase(path: path)
        try migrate()
    }

    // MARK: Schema

    private static let migrations: [String] = [
        """
        CREATE TABLE titles (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL, originalTitle TEXT, customTitle TEXT, year INTEGER,
            releaseDate TEXT, overview TEXT, genres JSON NOT NULL, runtimeMinutes INTEGER, rating REAL, originalLanguage TEXT,
            "cast" JSON NOT NULL, tmdbID INTEGER, imdbID TEXT, posterURL TEXT, backdropURL TEXT, customPoster TEXT,
            metadataState TEXT NOT NULL, metadataLanguage TEXT, addedAt REAL NOT NULL, favorite BOOLEAN NOT NULL, watchLater BOOLEAN NOT NULL);
        CREATE TABLE playables (
            id TEXT PRIMARY KEY, titleID TEXT NOT NULL REFERENCES titles(id) ON DELETE CASCADE, season INTEGER, episode INTEGER,
            lastEpisode INTEGER, name TEXT, overview TEXT, stillURL TEXT, runtimeMinutes INTEGER, airDate TEXT, addedAt REAL NOT NULL,
            position REAL NOT NULL, duration REAL NOT NULL, watched BOOLEAN NOT NULL, lastPlayedAt REAL);
        CREATE UNIQUE INDEX playables_slot ON playables(titleID, ifnull(season, -1), ifnull(episode, -1));
        CREATE TABLE versions (
            id TEXT PRIMARY KEY, playableID TEXT NOT NULL REFERENCES playables(id) ON DELETE CASCADE, filename TEXT NOT NULL, size INTEGER,
            resolution TEXT, videoCodec TEXT, hdr TEXT, audio TEXT, languages JSON NOT NULL, container TEXT, createdAt REAL NOT NULL);
        CREATE INDEX versions_playable ON versions(playableID);
        CREATE TABLE sources (
            id TEXT PRIMARY KEY, versionID TEXT NOT NULL UNIQUE REFERENCES versions(id) ON DELETE CASCADE, kind TEXT NOT NULL,
            host TEXT NOT NULL, status TEXT NOT NULL, identity TEXT, addedAt REAL NOT NULL);
        CREATE INDEX sources_identity ON sources(identity);
        CREATE TABLE files (
            id TEXT PRIMARY KEY, versionID TEXT NOT NULL UNIQUE REFERENCES versions(id) ON DELETE CASCADE, relativePath TEXT NOT NULL,
            size INTEGER NOT NULL, downloadedAt REAL NOT NULL);
        CREATE TABLE downloads (
            id TEXT PRIMARY KEY, versionID TEXT NOT NULL UNIQUE REFERENCES versions(id) ON DELETE CASCADE, state TEXT NOT NULL, issue TEXT,
            plan JSON, position REAL NOT NULL, createdAt REAL NOT NULL);
        CREATE TABLE collections (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, symbol TEXT NOT NULL, position INTEGER NOT NULL, createdAt REAL NOT NULL);
        CREATE TABLE collection_items (
            collectionID TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
            titleID TEXT NOT NULL REFERENCES titles(id) ON DELETE CASCADE, position INTEGER NOT NULL, PRIMARY KEY (collectionID, titleID));
        """,
    ]

    private func migrate() throws {
        let current = (try db.rows("PRAGMA user_version").first?["user_version"] as? Int64) ?? 0
        guard current <= Int64(Self.migrations.count) else {
            throw DatabaseError(code: -1, message: "The library was created by a newer version of Reel")
        }
        for (index, script) in Self.migrations.enumerated() where Int64(index) >= current {
            try db.transaction {
                for statement in script.split(separator: ";") where !statement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try db.run(String(statement))
                }
                try db.run("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    // MARK: Reading

    public func snapshot() throws -> LibrarySnapshot {
        try db.locked {
            let versions = try db.fetch(MediaVersion.self, "SELECT * FROM versions ORDER BY createdAt")
            let sources = Dictionary(try db.fetch(MediaSource.self, "SELECT * FROM sources").map { ($0.versionID, $0) }, uniquingKeysWith: { $1 })
            let files = Dictionary(try db.fetch(LocalFile.self, "SELECT * FROM files").map { ($0.versionID, $0) }, uniquingKeysWith: { $1 })
            let downloads = Dictionary(try db.fetch(DownloadRecord.self, "SELECT * FROM downloads").map { ($0.versionID, $0) }, uniquingKeysWith: { $1 })
            let versionsByPlayable = Dictionary(grouping: versions, by: \.playableID)
            let playables = Dictionary(grouping: try db.fetch(Playable.self, "SELECT * FROM playables ORDER BY season, episode, addedAt"), by: \.titleID)
            var snapshot = LibrarySnapshot()
            snapshot.items = try db.fetch(MediaTitle.self, "SELECT * FROM titles ORDER BY addedAt DESC").map { title in
                LibraryEntry(title: title, playables: (playables[title.id] ?? []).map { playable in
                    PlayableItem(playable: playable, versions: (versionsByPlayable[playable.id] ?? []).map {
                        VersionItem(version: $0, source: sources[$0.id], file: files[$0.id], download: downloads[$0.id])
                    })
                })
            }
            let members = Dictionary(grouping: try db.rows("SELECT * FROM collection_items ORDER BY position"), by: { $0["collectionID"] as? String ?? "" })
            snapshot.collections = try db.fetch(MediaCollection.self, "SELECT * FROM collections ORDER BY position, createdAt").map {
                CollectionItem(collection: $0, titleIDs: (members[$0.id] ?? []).compactMap { $0["titleID"] as? String })
            }
            return snapshot
        }
    }

    public func version(_ id: String) throws -> MediaVersion? { try db.fetch(MediaVersion.self, "SELECT * FROM versions WHERE id = ?", [.text(id)]).first }
    public func source(versionID: String) throws -> MediaSource? { try db.fetch(MediaSource.self, "SELECT * FROM sources WHERE versionID = ?", [.text(versionID)]).first }
    public func file(versionID: String) throws -> LocalFile? { try db.fetch(LocalFile.self, "SELECT * FROM files WHERE versionID = ?", [.text(versionID)]).first }
    public func files() throws -> [LocalFile] { try db.fetch(LocalFile.self, "SELECT * FROM files") }
    public func download(_ id: String) throws -> DownloadRecord? { try db.fetch(DownloadRecord.self, "SELECT * FROM downloads WHERE id = ?", [.text(id)]).first }
    public func download(versionID: String) throws -> DownloadRecord? { try db.fetch(DownloadRecord.self, "SELECT * FROM downloads WHERE versionID = ?", [.text(versionID)]).first }
    public func downloads() throws -> [DownloadRecord] { try db.fetch(DownloadRecord.self, "SELECT * FROM downloads ORDER BY position") }
    public func title(_ id: String) throws -> MediaTitle? { try db.fetch(MediaTitle.self, "SELECT * FROM titles WHERE id = ?", [.text(id)]).first }
    public func playable(_ id: String) throws -> Playable? { try db.fetch(Playable.self, "SELECT * FROM playables WHERE id = ?", [.text(id)]).first }

    // MARK: Importing

    /// Finds the film or show an import belongs to, tolerating different spellings.
    func existingTitle(like draft: MediaTitle) throws -> MediaTitle? {
        let sameKind = try db.fetch(MediaTitle.self, "SELECT * FROM titles WHERE kind = ?", [.text(draft.kind.rawValue)])
        if let tmdb = draft.tmdbID, let match = sameKind.first(where: { $0.tmdbID == tmdb }) { return match }
        if let imdb = draft.imdbID, let match = sameKind.first(where: { $0.imdbID == imdb }) { return match }
        let names = Set([draft.title, draft.originalTitle, draft.customTitle].compactMap { $0 }.map(TitleNormalizer.key))
        return sameKind.first { candidate in
            // Two titles with different provider IDs are different works even if they share a name.
            if let a = candidate.tmdbID, let b = draft.tmdbID, a != b { return false }
            let candidateNames = [candidate.title, candidate.originalTitle, candidate.customTitle].compactMap { $0 }.map(TitleNormalizer.key)
            guard candidateNames.contains(where: names.contains) else { return false }
            guard draft.kind == .movie, let a = candidate.year, let b = draft.year else { return true }
            return abs(a - b) <= 1
        }
    }

    public func findDuplicate(of draft: ImportDraft) throws -> DuplicateMatch {
        try db.locked {
            if let identity = draft.identity,
               let match = try db.fetch(MediaSource.self, "SELECT * FROM sources WHERE identity = ?", [.text(identity)]).first {
                return .sameFile(versionID: match.versionID)
            }
            guard let title = try existingTitle(like: draft.title),
                  let playable = try slot(titleID: title.id, season: draft.season, episode: draft.episode) else { return .none }
            let versions = try db.fetch(MediaVersion.self, "SELECT * FROM versions WHERE playableID = ?", [.text(playable.id)])
            if let same = versions.first(where: { $0.filename == draft.filename && $0.size != nil && $0.size == draft.size }) { return .sameFile(versionID: same.id) }
            return versions.isEmpty ? .none : .sameItem(playableID: playable.id)
        }
    }

    private func slot(titleID: String, season: Int?, episode: Int?) throws -> Playable? {
        try db.fetch(Playable.self, "SELECT * FROM playables WHERE titleID = ? AND ifnull(season, -1) = ? AND ifnull(episode, -1) = ?",
                     [.text(titleID), .integer(Int64(season ?? -1)), .integer(Int64(episode ?? -1))]).first
    }

    @discardableResult
    public func importMedia(_ draft: ImportDraft, mode: ImportMode = .add) throws -> ImportResult {
        try db.transaction {
            if case .replaceSource(let versionID) = mode {
                guard var version = try version(versionID), let playable = try playable(version.playableID) else { throw DatabaseError(code: -1, message: "Version not found") }
                version.filename = draft.filename
                version.size = draft.size
                version.apply(ReleaseName.parse(draft.filename))
                try db.save(version, in: "versions")
                try db.run("DELETE FROM sources WHERE versionID = ?", [.text(versionID)])
                let source = MediaSource(versionID: versionID, kind: draft.sourceKind, host: draft.host, identity: draft.identity)
                try db.save(source, in: "sources")
                return ImportResult(titleID: playable.titleID, playableID: playable.id, versionID: versionID, sourceID: source.id)
            }
            var title = draft.title
            if let existing = try existingTitle(like: draft.title) {
                title = existing
                if existing.metadataState == .missing || existing.metadataState == .uncertain, draft.title.metadataState != .missing {
                    title = existing.merging(draft.title)
                    try db.save(title, in: "titles")
                }
            } else { try db.save(title, in: "titles") }

            var playable: Playable
            if let existing = try slot(titleID: title.id, season: draft.season, episode: draft.episode) { playable = existing } else {
                playable = Playable(titleID: title.id, season: draft.season, episode: draft.episode, lastEpisode: draft.lastEpisode)
                playable.runtimeMinutes = title.kind == .movie ? title.runtimeMinutes : nil
            }
            if let details = draft.episodeDetails { playable.apply(details) }
            try db.save(playable, in: "playables")
            let version = MediaVersion(playableID: playable.id, filename: draft.filename, size: draft.size)
            try db.save(version, in: "versions")
            let source = MediaSource(versionID: version.id, kind: draft.sourceKind, host: draft.host, identity: draft.identity)
            try db.save(source, in: "sources")
            return ImportResult(titleID: title.id, playableID: playable.id, versionID: version.id, sourceID: source.id)
        }
    }

    // MARK: Editing

    public func update(_ title: MediaTitle) throws { try db.save(title, in: "titles") }
    public func update(_ playable: Playable) throws { try db.save(playable, in: "playables") }

    public func mutateTitle(_ id: String, _ change: (inout MediaTitle) -> Void) throws {
        try db.transaction {
            guard var title = try title(id) else { return }
            change(&title)
            try db.save(title, in: "titles")
        }
    }

    public func setSourceStatus(_ status: SourceStatus, versionID: String) throws {
        try db.run("UPDATE sources SET status = ? WHERE versionID = ?", [.text(status.rawValue), .text(versionID)])
    }

    public func setVersionSize(_ size: Int64, versionID: String) throws {
        try db.run("UPDATE versions SET size = ? WHERE id = ?", [.integer(size), .text(versionID)])
    }

    /// Corrects a wrong identification: moves one film or episode to another title
    /// and slot. History, versions and files move with it.
    @discardableResult
    public func reassign(playableID: String, to newTitle: MediaTitle, season: Int?, episode: Int?) throws -> String {
        try db.transaction {
            guard var playable = try playable(playableID) else { throw DatabaseError(code: -1, message: "Item not found") }
            let oldTitleID = playable.titleID
            var target = try existingTitle(like: newTitle) ?? newTitle
            if target.id == newTitle.id || target.id == oldTitleID { target = target.merging(newTitle) }
            target.metadataState = .confirmed
            if target.id != oldTitleID, try title(target.id) == nil, let old = try title(oldTitleID) {
                let siblings = try db.fetch(Playable.self, "SELECT * FROM playables WHERE titleID = ?", [.text(oldTitleID)])
                if siblings.count == 1 { // Nothing else uses the wrong title, so correct it in place.
                    target.id = oldTitleID
                    target.addedAt = old.addedAt
                    target.favorite = old.favorite
                    target.watchLater = old.watchLater
                }
            }
            try db.save(target, in: "titles")
            if let occupied = try slot(titleID: target.id, season: season, episode: episode), occupied.id != playable.id {
                // The right entry already exists: merge the versions into it.
                try db.run("UPDATE versions SET playableID = ? WHERE playableID = ?", [.text(occupied.id), .text(playable.id)])
                try db.run("DELETE FROM playables WHERE id = ?", [.text(playable.id)])
            } else {
                playable.titleID = target.id
                playable.season = season
                playable.episode = episode
                playable.lastEpisode = nil
                playable.name = nil; playable.overview = nil; playable.stillURL = nil; playable.airDate = nil
                try db.save(playable, in: "playables")
            }
            if target.id != oldTitleID { try copyMembership(from: oldTitleID, to: target.id) }
            try removeEmptyTitles()
            return target.id
        }
    }

    private func copyMembership(from old: String, to new: String) throws {
        try db.run("INSERT OR IGNORE INTO collection_items (collectionID, titleID, position) SELECT collectionID, ?, position FROM collection_items WHERE titleID = ?", [.text(new), .text(old)])
    }

    private func removeEmptyTitles() throws {
        try db.run("DELETE FROM titles WHERE id NOT IN (SELECT titleID FROM playables)")
    }

    // MARK: Removing

    /// Removes library entries. Callers delete files and secrets first; the
    /// returned versions say which ones existed.
    @discardableResult
    public func removeTitle(_ id: String) throws -> [MediaVersion] {
        try db.transaction {
            let versions = try db.fetch(MediaVersion.self, "SELECT v.* FROM versions v JOIN playables p ON p.id = v.playableID WHERE p.titleID = ?", [.text(id)])
            try db.run("DELETE FROM titles WHERE id = ?", [.text(id)])
            return versions
        }
    }

    public func removePlayable(_ id: String) throws {
        try db.transaction { try db.run("DELETE FROM playables WHERE id = ?", [.text(id)]); try removeEmptyTitles() }
    }

    public func removeVersion(_ id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM versions WHERE id = ?", [.text(id)])
            try db.run("DELETE FROM playables WHERE id NOT IN (SELECT playableID FROM versions)")
            try removeEmptyTitles()
        }
    }

    // MARK: Files and downloads

    public func save(_ file: LocalFile) throws {
        try db.transaction {
            try db.run("DELETE FROM files WHERE versionID = ?", [.text(file.versionID)])
            try db.save(file, in: "files")
            try db.run("UPDATE versions SET size = ? WHERE id = ?", [.integer(file.size), .text(file.versionID)])
        }
    }

    public func removeFile(versionID: String) throws { try db.run("DELETE FROM files WHERE versionID = ?", [.text(versionID)]) }
    public func save(_ download: DownloadRecord) throws { try db.save(download, in: "downloads") }
    public func removeDownload(_ id: String) throws { try db.run("DELETE FROM downloads WHERE id = ?", [.text(id)]) }

    // MARK: Watching

    public func recordPlayback(playableID: String, position: Double, duration: Double, at date: Date = Date()) throws {
        try db.transaction {
            guard var playable = try playable(playableID), position.isFinite, duration.isFinite else { return }
            playable.position = max(0, position)
            if duration > 0 { playable.duration = duration }
            playable.lastPlayedAt = date
            if playable.progress >= Playback.watchedThreshold {
                playable.watched = true
                playable.position = 0
            } else if position > 30 { playable.watched = false }
            try db.save(playable, in: "playables")
        }
    }

    public func setWatched(_ watched: Bool, playableIDs: [String]) throws {
        try db.transaction {
            for id in playableIDs { try db.run("UPDATE playables SET watched = ?, position = 0 WHERE id = ?", [.integer(watched ? 1 : 0), .text(id)]) }
        }
    }

    // MARK: Collections

    public func save(_ collection: MediaCollection) throws { try db.save(collection, in: "collections") }
    public func removeCollection(_ id: String) throws { try db.run("DELETE FROM collections WHERE id = ?", [.text(id)]) }

    public func add(titleIDs: [String], to collectionID: String) throws {
        try db.transaction {
            var next = (try db.rows("SELECT ifnull(max(position), -1) + 1 AS next FROM collection_items WHERE collectionID = ?", [.text(collectionID)]).first?["next"] as? Int64) ?? 0
            for id in titleIDs {
                try db.run("INSERT OR IGNORE INTO collection_items (collectionID, titleID, position) VALUES (?, ?, ?)", [.text(collectionID), .text(id), .integer(next)])
                next += 1
            }
        }
    }

    public func remove(titleIDs: [String], from collectionID: String) throws {
        try db.transaction { for id in titleIDs { try db.run("DELETE FROM collection_items WHERE collectionID = ? AND titleID = ?", [.text(collectionID), .text(id)]) } }
    }

    public func reorder(collectionID: String, titleIDs: [String]) throws {
        try db.transaction {
            for (index, id) in titleIDs.enumerated() {
                try db.run("UPDATE collection_items SET position = ? WHERE collectionID = ? AND titleID = ?", [.integer(Int64(index)), .text(collectionID), .text(id)])
            }
        }
    }

    public func reorderCollections(_ ids: [String]) throws {
        try db.transaction { for (index, id) in ids.enumerated() { try db.run("UPDATE collections SET position = ? WHERE id = ?", [.integer(Int64(index)), .text(id)]) } }
    }
}

extension MediaTitle {
    /// Takes descriptive fields from `other` but keeps identity and everything the user set.
    public func merging(_ other: MediaTitle) -> MediaTitle {
        var result = other
        result.id = id
        result.addedAt = addedAt
        result.favorite = favorite || other.favorite
        result.watchLater = watchLater || other.watchLater
        result.customTitle = customTitle ?? other.customTitle
        result.customPoster = customPoster ?? other.customPoster
        return result
    }
}

extension Playable {
    public mutating func apply(_ details: EpisodeMetadata) {
        name = details.name ?? name
        overview = details.overview ?? overview
        stillURL = details.stillURL ?? stillURL
        runtimeMinutes = details.runtimeMinutes ?? runtimeMinutes
        airDate = details.airDate ?? airDate
    }
}
