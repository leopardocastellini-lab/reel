import Foundation

/// How one file is split into independently downloaded ranges.
///
/// Ranges make long downloads robust: a finished range is never lost, and a
/// renewed link only has to supply the ranges still missing. This works with any
/// server that supports ranges, even one that sends no ETag, which iOS would
/// otherwise require before it can resume anything.
public struct DownloadPlan: Codable, Equatable, Hashable, Sendable {
    public var total: Int64
    public var segmentSize: Int64
    public var completed: Set<Int>
    public var supportsRange: Bool
    public var etag: String?
    public var headHash: String
    public var filename: String
    public var container: MediaContainer
    /// Distinguishes this attempt from earlier ones, so that bytes arriving late
    /// from an abandoned attempt can never end up in a new file.
    public var generation = String(newID().prefix(8))

    static let mebibyte: Int64 = 1 << 20

    public init(file: ResolvedFile, segmentSize: Int64? = nil) {
        total = file.size ?? 0
        supportsRange = file.supportsRange && total > 0
        etag = file.etag
        headHash = file.headHash
        filename = file.filename
        container = file.container
        completed = []
        // Small enough that a pause loses little, few enough that iOS can hold them all at once.
        let ideal = total / 160
        let clamped = min(max(ideal, 32 * Self.mebibyte), 256 * Self.mebibyte)
        self.segmentSize = segmentSize ?? (clamped / Self.mebibyte) * Self.mebibyte
    }

    /// A single request without a range, for servers that cannot resume.
    public static let wholeFile = -1

    public var segmentCount: Int { supportsRange ? Int((total + segmentSize - 1) / segmentSize) : 1 }

    public var missing: [Int] {
        guard supportsRange else { return completed.contains(Self.wholeFile) ? [] : [Self.wholeFile] }
        return (0..<segmentCount).filter { !completed.contains($0) }
    }

    public func range(of segment: Int) -> Range<Int64> {
        guard segment != Self.wholeFile else { return 0..<total }
        let start = Int64(segment) * segmentSize
        return start..<min(start + segmentSize, total)
    }

    public var completedBytes: Int64 { completed.reduce(0) { $0 + Int64(range(of: $1).count) } }
    public var remainingBytes: Int64 { max(0, total - completedBytes) }
    public var isComplete: Bool { missing.isEmpty }

    /// Extra room for ranges that are downloaded but not yet merged.
    public var workingBytes: Int64 { supportsRange ? min(2 * segmentSize, total) : 0 }

    /// Whether a renewed link still serves the file this plan was made for.
    public func describesSameFile(as file: ResolvedFile) -> Bool {
        guard file.size == total, file.container == container, file.headHash == headHash else { return false }
        return !supportsRange || file.supportsRange
    }
}

/// Merges finished ranges into the final file. Each range is copied in small
/// blocks and deleted at once, so at most one range exists twice.
public enum PartialFile {
    static let blockSize = 4 << 20

    public static func prepare(_ url: URL, size: Int64) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            ReelPaths.excludeFromBackup(url)
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        // Sets the length without writing: the file only occupies what has arrived.
        if try handle.seekToEnd() != UInt64(size) { try handle.truncate(atOffset: UInt64(size)) }
    }

    public static func merge(_ segment: URL, into target: URL, at offset: Int64) throws {
        let input = try FileHandle(forReadingFrom: segment)
        let output = try FileHandle(forUpdating: target)
        defer { try? input.close(); try? output.close() }
        try output.seek(toOffset: UInt64(offset))
        while try autoreleased({
            guard let block = try input.read(upToCount: blockSize), !block.isEmpty else { return false }
            try output.write(contentsOf: block)
            return true
        }) {}
        // Must be on disk before the range is recorded as complete.
        try output.synchronize()
        try FileManager.default.removeItem(at: segment)
    }

    public static func read(_ url: URL, range: Range<Int64>) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.lowerBound))
        return try handle.read(upToCount: Int(range.count)) ?? Data()
    }

    private static func autoreleased<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }
}

/// Average speed over the last few seconds.
struct SpeedMeter {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    private let window: TimeInterval = 8

    mutating func add(_ bytes: Int64, at time: TimeInterval) {
        // Bytes go down when a range is restarted; measuring starts over then.
        if let last = samples.last, bytes < last.bytes { samples.removeAll() }
        samples.append((time, bytes))
        samples.removeAll { time - $0.time > window }
    }

    var bytesPerSecond: Double {
        guard let first = samples.first, let last = samples.last, last.time - first.time > 0.5 else { return 0 }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }
}
