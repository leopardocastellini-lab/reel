import Foundation

/// Where Reel keeps things. Videos live in the visible Documents folder, so other
/// players can open them even if Reel itself cannot start.
public struct ReelPaths: Sendable {
    public let media: URL
    public let support: URL

    public init(media: URL, support: URL) throws {
        self.media = media
        self.support = support
        for folder in [media, support, partial, staging, artwork] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        // Films can be downloaded again; they must not fill an iCloud backup.
        for folder in [media, partial, staging, artwork] { Self.excludeFromBackup(folder) }
    }

    public var database: URL { support.appendingPathComponent("Library.sqlite") }
    public var partial: URL { support.appendingPathComponent("Partial", isDirectory: true) }
    public var staging: URL { support.appendingPathComponent("Staging", isDirectory: true) }
    public var artwork: URL { support.appendingPathComponent("Artwork", isDirectory: true) }

    public func url(for file: LocalFile) -> URL { media.appendingPathComponent(file.relativePath) }
    public func partialFile(_ downloadID: String) -> URL { partial.appendingPathComponent("\(downloadID).part") }

    static func excludeFromBackup(_ url: URL) {
        #if canImport(Darwin)
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        #endif
    }

    /// "Movies/Example (2025)/Example.2025.mkv" or "TV/Show/Season 02/Show.S02E04.mkv".
    public static func relativePath(title: MediaTitle, playable: Playable, filename: String) -> String {
        var name = title.displayTitle
        if let year = title.year { name += " (\(year))" }
        let folder = safe(name)
        if title.kind == .movie { return "Movies/\(folder)/\(safe(filename))" }
        guard let season = playable.season else { return "TV/\(folder)/\(safe(filename))" }
        return "TV/\(folder)/\(String(format: "Season %02d", season))/\(safe(filename))"
    }

    static func safe(_ name: String) -> String {
        var text = name.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)).joined(separator: " ")
        while text.hasPrefix(".") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { text = "Video" }
        guard text.utf8.count > 200 else { return text }
        let ext = (text as NSString).pathExtension
        var stem = (text as NSString).deletingPathExtension
        while stem.utf8.count > 190 - ext.utf8.count { stem.removeLast() }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// Picks a name that is not taken yet: "Film.mkv", "Film (2).mkv", …
    func freeDestination(_ relativePath: String) -> String {
        let stem = (relativePath as NSString).deletingPathExtension
        let ext = (relativePath as NSString).pathExtension
        var candidate = relativePath
        var number = 2
        while FileManager.default.fileExists(atPath: media.appendingPathComponent(candidate).path) {
            candidate = "\(stem) (\(number)).\(ext)"
            number += 1
        }
        return candidate
    }

    // MARK: Sizes and removal

    public static func size(of url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// Space actually occupied, which for a partial file is less than its nominal length.
    public static func allocatedSize(of folder: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            #if canImport(Darwin)
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
            #else
            total += size(of: url) ?? 0
            #endif
        }
        return total
    }

    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub"]

    /// Subtitle files next to a video that share its name: "Film.mkv" → "Film.it.srt".
    public func subtitles(for file: LocalFile) -> [URL] {
        let video = url(for: file)
        let stem = video.deletingPathExtension().lastPathComponent
        let siblings = (try? FileManager.default.contentsOfDirectory(at: video.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        return siblings.filter { url in
            guard Self.subtitleExtensions.contains(url.pathExtension.lowercased()) else { return false }
            let name = url.deletingPathExtension().lastPathComponent
            return name == stem || name.hasPrefix(stem + ".")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Copies a subtitle beside the video under a matching name.
    public func addSubtitle(_ source: URL, to file: LocalFile) throws -> URL {
        let video = url(for: file)
        let stem = video.deletingPathExtension().lastPathComponent
        var label = Self.safe(source.deletingPathExtension().lastPathComponent)
        if label.hasPrefix(stem) { label = String(label.dropFirst(stem.count)).trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
        let name = label.isEmpty ? stem : "\(stem).\(label)"
        let target = video.deletingLastPathComponent().appendingPathComponent("\(name).\(source.pathExtension.lowercased())")
        if target.standardizedFileURL == source.standardizedFileURL { return target }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    /// Deletes the video, its subtitles and any folder left empty. Touches nothing outside the media folder.
    public func delete(_ file: LocalFile) throws {
        let target = url(for: file).standardizedFileURL
        let root = media.standardizedFileURL.path
        guard target.path.hasPrefix(root + "/") else { throw CocoaError(.fileWriteNoPermission) }
        for subtitle in subtitles(for: file) { try? FileManager.default.removeItem(at: subtitle) }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        var folder = target.deletingLastPathComponent()
        while folder.path.hasPrefix(root + "/"), (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
            folder.deleteLastPathComponent()
        }
    }
}

public struct ReconcileReport: Equatable, Sendable {
    /// Versions whose file vanished, for example because it was deleted in the Files app.
    public var missing: [String] = []
    public var damaged: [String] = []
}

public enum Reconciler {
    /// Makes the database agree with the disk: nothing counts as downloaded unless
    /// its file exists, has the right size and starts like a video.
    @discardableResult
    public static func run(store: LibraryStore, paths: ReelPaths) throws -> ReconcileReport {
        var report = ReconcileReport()
        for file in try store.files() {
            switch check(paths.url(for: file), expectedSize: file.size) {
            case .good: continue
            case .missing: report.missing.append(file.versionID)
            case .damaged: report.damaged.append(file.versionID)
            }
            try store.removeFile(versionID: file.versionID)
        }
        // Leftovers of downloads that no longer exist. The folders are listed before the
        // database is read: a download starting right now is always recorded before its
        // file appears, so it cannot be mistaken for a leftover.
        let found = [paths.partial, paths.staging].flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        let known = Set(try store.downloads().map(\.id))
        for url in found where !known.contains(url.deletingPathExtension().lastPathComponent) { try? FileManager.default.removeItem(at: url) }
        return report
    }

    public enum FileCheck: Equatable, Sendable { case good, missing, damaged }

    public static func check(_ url: URL, expectedSize: Int64?) -> FileCheck {
        guard let size = ReelPaths.size(of: url) else { return .missing }
        guard size > 0, expectedSize == nil || size == expectedSize, let handle = try? FileHandle(forReadingFrom: url) else { return .damaged }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1024), MediaContainer.detect(head) != nil else { return .damaged }
        return .good
    }
}
