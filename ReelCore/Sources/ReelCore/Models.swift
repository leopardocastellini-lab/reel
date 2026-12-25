import Foundation

public func newID() -> String { UUID().uuidString.lowercased() }

public enum TitleKind: String, Codable, Sendable, CaseIterable { case movie, show }

public enum MetadataState: String, Codable, Sendable {
    /// Nothing looked up yet, or no provider reachable.
    case missing
    /// Filled in automatically with a confident match.
    case matched
    /// A guess the user may want to check.
    case uncertain
    /// Chosen or edited by the user; never replaced automatically.
    case confirmed
}

public struct CastMember: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var role: String?
    public init(name: String, role: String? = nil) { self.name = name; self.role = role }
}

/// A film or a TV show.
public struct MediaTitle: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String = newID()
    public var kind: TitleKind
    public var title: String
    public var originalTitle: String?
    public var customTitle: String?
    public var year: Int?
    public var releaseDate: String?
    public var overview: String?
    public var genres: [String] = []
    public var runtimeMinutes: Int?
    public var rating: Double?
    public var originalLanguage: String?
    public var cast: [CastMember] = []
    public var tmdbID: Int?
    public var imdbID: String?
    public var posterURL: String?
    public var backdropURL: String?
    /// File name inside the artwork folder of a poster picked by the user.
    public var customPoster: String?
    public var metadataState: MetadataState = .missing
    public var metadataLanguage: String?
    public var addedAt: Date = Date()
    public var favorite: Bool = false
    public var watchLater: Bool = false

    public init(kind: TitleKind, title: String, year: Int? = nil) {
        self.kind = kind
        self.title = title
        self.year = year
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return title
    }
}

/// Something that can be played: the film itself, or one episode.
public struct Playable: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String = newID()
    public var titleID: String
    public var season: Int?
    public var episode: Int?
    /// Set when one file contains several episodes.
    public var lastEpisode: Int?
    public var name: String?
    public var overview: String?
    public var stillURL: String?
    public var runtimeMinutes: Int?
    public var airDate: String?
    public var addedAt: Date = Date()
    public var position: Double = 0
    public var duration: Double = 0
    public var watched: Bool = false
    public var lastPlayedAt: Date?

    public init(titleID: String, season: Int? = nil, episode: Int? = nil, lastEpisode: Int? = nil) {
        self.titleID = titleID
        self.season = season
        self.episode = episode
        self.lastEpisode = lastEpisode
    }

    public var progress: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    public var isInProgress: Bool { !watched && position > 30 && progress < Playback.watchedThreshold }

    public var episodeCode: String? {
        guard let season, let episode else { return nil }
        let base = String(format: "S%02dE%02d", season, episode)
        return lastEpisode.map { base + String(format: "–E%02d", $0) } ?? base
    }
}

public enum Playback {
    /// Credits usually start around here.
    public static let watchedThreshold = 0.93
}

/// One concrete encode of a playable (for example the 2160p and the 1080p file).
public struct MediaVersion: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String = newID()
    public var playableID: String
    public var filename: String
    public var size: Int64?
    public var resolution: String?
    public var videoCodec: String?
    public var hdr: String?
    public var audio: String?
    public var languages: [String] = []
    public var container: String?
    public var createdAt: Date = Date()

    public init(playableID: String, filename: String, size: Int64? = nil) {
        self.playableID = playableID
        self.filename = filename
        self.size = size
        apply(ReleaseName.parse(filename))
    }

    mutating func apply(_ release: ReleaseName) {
        resolution = release.resolution
        videoCodec = release.videoCodec
        hdr = release.hdr
        audio = release.audio
        languages = release.languages
        container = release.container
    }

    /// "2160p · HEVC · Dolby Vision"
    public var qualityLabel: String { [resolution, videoCodec, hdr].compactMap { $0 }.joined(separator: " · ") }
}

public enum SourceKind: String, Codable, Sendable { case direct, realDebrid, resolver }

public enum SourceStatus: String, Codable, Sendable { case ok, unverified, expired }

/// Where a version can be fetched from. The address itself is a credential and
/// lives in the Keychain under `SecretKey.source(id)`; only the host is kept here.
public struct MediaSource: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String = newID()
    public var versionID: String
    public var kind: SourceKind
    public var host: String
    public var status: SourceStatus = .unverified
    /// Hash that recognises the same file being added twice without storing its address.
    public var identity: String?
    public var addedAt: Date = Date()

    public init(versionID: String, kind: SourceKind, host: String, identity: String? = nil) {
        self.versionID = versionID
        self.kind = kind
        self.host = host
        self.identity = identity
    }
}

public struct LocalFile: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String = newID()
    public var versionID: String
    /// Relative to the media folder; absolute container paths change between launches.
    public var relativePath: String
    public var size: Int64
    public var downloadedAt: Date = Date()

    public init(versionID: String, relativePath: String, size: Int64) {
        self.versionID = versionID
        self.relativePath = relativePath
        self.size = size
    }
}

public struct MediaCollection: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String = newID()
    public var name: String
    public var symbol: String
    public var position: Int = 0
    public var createdAt: Date = Date()

    public init(name: String, symbol: String = "rectangle.stack") {
        self.name = name
        self.symbol = symbol
    }
}

// MARK: Downloads

public enum DownloadState: String, Codable, Sendable {
    case queued, resolving, downloading, paused, failed, sourceExpired

    public var isActive: Bool { self == .resolving || self == .downloading }

    /// Transitions the coordinator is allowed to make.
    public func canBecome(_ next: DownloadState) -> Bool {
        if self == next { return true }
        switch self {
        case .queued: return true
        case .resolving: return true
        case .downloading: return true
        case .paused, .failed, .sourceExpired: return next == .queued || next == .paused
        }
    }
}

public enum DownloadIssue: String, Codable, Sendable, Error {
    case network, server, rateLimited, noSpace, sourceExpired, notMedia, placeholder
    case accountMissing, accountInvalid, accountNotPremium, refused
    case fileChanged, corrupted, unknown

    /// Problems that go away by themselves are retried without asking.
    public var isTransient: Bool { self == .network || self == .server || self == .rateLimited }
}

public struct DownloadRecord: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String = newID()
    public var versionID: String
    public var state: DownloadState = .queued
    public var issue: DownloadIssue?
    public var plan: DownloadPlan?
    public var position: Double = Date().timeIntervalSince1970
    public var createdAt: Date = Date()

    public init(versionID: String) { self.versionID = versionID }
}

// MARK: Assembled view of the library

public enum ItemStatus: String, Sendable, CaseIterable {
    case saved, resolving, queued, downloading, paused, downloaded, failed, sourceExpired
}

public struct VersionItem: Identifiable, Equatable, Hashable, Sendable {
    public var version: MediaVersion
    public var source: MediaSource?
    public var file: LocalFile?
    public var download: DownloadRecord?
    public var id: String { version.id }

    public var status: ItemStatus {
        if file != nil { return .downloaded }
        if let download { return ItemStatus(rawValue: download.state.rawValue) ?? .queued }
        return source?.status == .expired ? .sourceExpired : .saved
    }
}

public struct PlayableItem: Identifiable, Equatable, Hashable, Sendable {
    public var playable: Playable
    public var versions: [VersionItem]
    public var id: String { playable.id }

    /// The version to act on by default: one already on the device, else one in progress, else the newest.
    public var preferred: VersionItem? {
        versions.first { $0.file != nil } ?? versions.first { $0.download != nil } ?? versions.last
    }
    public var status: ItemStatus { preferred?.status ?? .saved }
    public var isDownloaded: Bool { versions.contains { $0.file != nil } }
    public var localBytes: Int64 { versions.reduce(0) { $0 + ($1.file?.size ?? 0) } }
}

public struct LibraryEntry: Identifiable, Equatable, Hashable, Sendable {
    public var title: MediaTitle
    public var playables: [PlayableItem]
    public var id: String { title.id }

    public var isDownloaded: Bool { playables.contains(where: \.isDownloaded) }
    public var isFullyDownloaded: Bool { !playables.isEmpty && playables.allSatisfy(\.isDownloaded) }
    public var isDownloading: Bool {
        playables.contains { $0.versions.contains { [.resolving, .queued, .downloading, .paused].contains($0.status) } }
    }
    public var isWatched: Bool { !playables.isEmpty && playables.allSatisfy(\.playable.watched) }
    public var localBytes: Int64 { playables.reduce(0) { $0 + $1.localBytes } }
    public var totalBytes: Int64 { playables.reduce(0) { $0 + ($1.preferred?.file?.size ?? $1.preferred?.version.size ?? 0) } }
    public var lastPlayedAt: Date? { playables.compactMap(\.playable.lastPlayedAt).max() }
    public var lastAddedAt: Date { playables.map(\.playable.addedAt).max() ?? title.addedAt }
    public var lastDownloadedAt: Date? { playables.flatMap(\.versions).compactMap { $0.file?.downloadedAt }.max() }
    public var seasons: [Int] { Array(Set(playables.compactMap(\.playable.season))).sorted() }

    /// What pressing Play should start: the item in progress, else the first unwatched, else the first.
    public var nextUp: PlayableItem? {
        let inProgress = playables.filter(\.playable.isInProgress)
            .max { ($0.playable.lastPlayedAt ?? .distantPast) < ($1.playable.lastPlayedAt ?? .distantPast) }
        return inProgress ?? playables.first { !$0.playable.watched && $0.isDownloaded } ?? playables.first { !$0.playable.watched } ?? playables.first
    }

    public func following(_ playableID: String) -> PlayableItem? {
        guard let index = playables.firstIndex(where: { $0.id == playableID }), index + 1 < playables.count else { return nil }
        return playables[index + 1]
    }
}

public struct CollectionItem: Identifiable, Equatable, Hashable, Sendable {
    public var collection: MediaCollection
    /// In the user's custom order.
    public var titleIDs: [String]
    public var id: String { collection.id }
}

public struct LibrarySnapshot: Equatable, Sendable {
    public var items: [LibraryEntry] = []
    public var collections: [CollectionItem] = []
    public init() {}

    public func item(_ id: String?) -> LibraryEntry? { items.first { $0.id == id } }

    public func locate(versionID: String) -> (item: LibraryEntry, playable: PlayableItem, version: VersionItem)? {
        for item in items { for playable in item.playables { for version in playable.versions where version.id == versionID { return (item, playable, version) } } }
        return nil
    }

    public func locate(playableID: String) -> (item: LibraryEntry, playable: PlayableItem)? {
        for item in items { for playable in item.playables where playable.id == playableID { return (item, playable) } }
        return nil
    }
}
