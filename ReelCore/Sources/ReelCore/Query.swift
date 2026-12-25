import Foundation

public enum LibrarySort: String, CaseIterable, Codable, Sendable {
    case title, dateAdded, releaseYear, fileSize, runtime, lastWatched, downloadStatus, custom
}

public enum StatusFilter: String, CaseIterable, Codable, Sendable { case downloaded, notDownloaded, downloading, watched, unwatched }

public struct LibraryQuery: Equatable, Sendable {
    public var kind: TitleKind?
    public var statuses: Set<StatusFilter> = []
    public var genre: String?
    public var language: String?
    public var resolution: String?
    public var search = ""
    public var sort: LibrarySort = .dateAdded
    public var ascending = false

    public init(kind: TitleKind? = nil, sort: LibrarySort = .dateAdded, ascending: Bool = false) {
        self.kind = kind
        self.sort = sort
        self.ascending = ascending
    }

    public var isFiltered: Bool { !statuses.isEmpty || genre != nil || language != nil || resolution != nil }

    public mutating func clearFilters() { statuses = []; genre = nil; language = nil; resolution = nil }

    /// `items` must already be in custom order for the `.custom` sort.
    public func apply(to items: [LibraryEntry]) -> [LibraryEntry] {
        let words = TitleNormalizer.key(search).split(separator: " ").map(String.init)
        let filtered = items.filter { matches($0, words: words) }
        if sort == .custom { return ascending ? filtered : filtered.reversed() }
        // Titles break ties so the order never flickers.
        let keyed = filtered.map { ($0, TitleNormalizer.sortKey($0.title.displayTitle)) }
        return keyed.sorted { left, right in
            let order = compare(left, right)
            if order == .orderedSame { return left.1 < right.1 }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }.map(\.0)
    }

    private func compare(_ left: (LibraryEntry, String), _ right: (LibraryEntry, String)) -> ComparisonResult {
        func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
        let (a, b) = (left.0, right.0)
        switch sort {
        case .title: return order(left.1, right.1)
        case .dateAdded: return order(a.lastAddedAt, b.lastAddedAt)
        case .releaseYear: return order(a.title.year ?? 0, b.title.year ?? 0)
        case .fileSize: return order(a.totalBytes, b.totalBytes)
        case .runtime: return order(a.title.runtimeMinutes ?? 0, b.title.runtimeMinutes ?? 0)
        case .lastWatched: return order(a.lastPlayedAt ?? .distantPast, b.lastPlayedAt ?? .distantPast)
        case .downloadStatus: return order(rank(a), rank(b))
        case .custom: return .orderedSame
        }
    }

    private func rank(_ item: LibraryEntry) -> Int { item.isDownloaded ? 2 : item.isDownloading ? 1 : 0 }

    private func matches(_ item: LibraryEntry, words: [String]) -> Bool {
        if let kind, item.title.kind != kind { return false }
        if let genre, !item.title.genres.contains(genre) { return false }
        let versions = item.playables.flatMap(\.versions).map(\.version)
        if let resolution, !versions.contains(where: { $0.resolution == resolution }) { return false }
        if let language, item.title.originalLanguage != language, !versions.contains(where: { $0.languages.contains(language) }) { return false }
        // Within a pair such as watched/unwatched the choices widen the result; across pairs they narrow it.
        for group in [[StatusFilter.downloaded, .notDownloaded, .downloading], [.watched, .unwatched]] {
            let chosen = group.filter(statuses.contains)
            if !chosen.isEmpty, !chosen.contains(where: { holds($0, item) }) { return false }
        }
        guard !words.isEmpty else { return true }
        let title = item.title
        var haystack = [title.title, title.originalTitle, title.customTitle, title.year.map(String.init)].compactMap { $0 }
        haystack += title.genres + title.cast.map(\.name) + item.playables.compactMap(\.playable.name)
        let text = " " + TitleNormalizer.key(haystack.joined(separator: " "))
        return words.allSatisfy { text.contains(" \($0)") }
    }

    private func holds(_ status: StatusFilter, _ item: LibraryEntry) -> Bool {
        switch status {
        case .downloaded: return item.isDownloaded
        case .notDownloaded: return !item.isDownloaded
        case .downloading: return item.isDownloading
        case .watched: return item.isWatched
        case .unwatched: return !item.isWatched
        }
    }
}
