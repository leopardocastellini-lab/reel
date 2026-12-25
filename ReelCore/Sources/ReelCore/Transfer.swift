import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct TransferKey: Codable, Hashable, Sendable {
    public var downloadID: String
    public var segment: Int
    /// `DownloadPlan.generation` of the attempt this transfer belongs to.
    public var generation: String
}

public struct TransferRequest: Sendable {
    public var key: TransferKey
    public var url: URL
    /// nil requests the whole file.
    public var range: Range<Int64>?
    public var total: Int64
    public var allowsCellular: Bool
}

public enum TransferFailure: Error, Equatable, Sendable {
    /// The address stopped working; a new one is needed.
    case expired
    case server(Int)
    case rateLimited
    /// The server sent something other than the requested bytes.
    case wrongContent
    case fileChanged
    case noSpace
    case network
    case cancelled
}

public enum TransferEvent: Sendable {
    case progress(TransferKey, received: Int64)
    /// The bytes are complete and stored in the staging folder.
    case finished(TransferKey, URL)
    case failed(TransferKey, TransferFailure)
    /// iOS delivered everything that happened while the app was not running.
    case caughtUp
}

/// Moves bytes. Separate from the coordinator so its decisions can be tested
/// without iOS and its background daemon.
public protocol TransferBackend: AnyObject, Sendable {
    var events: AsyncStream<TransferEvent> { get }
    func start(_ requests: [TransferRequest])
    func cancel(downloadID: String) async
    func active() async -> Set<TransferKey>
}

public final class URLSessionTransferBackend: NSObject, TransferBackend, URLSessionDownloadDelegate, @unchecked Sendable {
    public let events: AsyncStream<TransferEvent>
    private let continuation: AsyncStream<TransferEvent>.Continuation
    private let staging: URL
    private var session: URLSession!
    private let lock = NSLock()
    private var lastReport: [Int: TimeInterval] = [:]
    private var outcome: [Int: TransferFailure] = [:]

    /// Travels with the task through relaunches, so nothing has to be remembered elsewhere.
    private struct Label: Codable {
        var key: TransferKey
        var start: Int64?
        var end: Int64?
        var total: Int64
    }

    public init(configuration: URLSessionConfiguration, staging: URL) {
        self.staging = staging
        (events, continuation) = AsyncStream.makeStream(of: TransferEvent.self)
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1 // Keeps events in order.
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    #if os(iOS)
    /// A session run by the system itself: it continues while Reel is suspended or
    /// the screen is locked, and starts Reel again when everything has finished.
    public static func backgroundConfiguration(identifier: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForResource = 14 * 24 * 3600
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return configuration
    }
    #endif

    public func start(_ requests: [TransferRequest]) {
        for request in requests {
            var native = URLRequest(url: request.url)
            native.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            native.setValue("Reel/1.0", forHTTPHeaderField: "User-Agent")
            #if canImport(Darwin)
            native.allowsCellularAccess = request.allowsCellular
            native.allowsExpensiveNetworkAccess = request.allowsCellular
            #endif
            if let range = request.range { native.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
            let task = session.downloadTask(with: native)
            #if canImport(Darwin)
            task.countOfBytesClientExpectsToReceive = request.range.map { Int64($0.count) } ?? request.total
            #endif
            let label = Label(key: request.key, start: request.range?.lowerBound, end: request.range?.upperBound, total: request.total)
            task.taskDescription = (try? JSONEncoder().encode(label)).map { String(decoding: $0, as: UTF8.self) }
            task.resume()
        }
    }

    public func cancel(downloadID: String) async {
        for task in await tasks() where Self.label(task)?.key.downloadID == downloadID { task.cancel() }
    }

    public func active() async -> Set<TransferKey> {
        Set(await tasks().filter { $0.state == .running || $0.state == .suspended }.compactMap { Self.label($0)?.key })
    }

    private func tasks() async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in session.getAllTasks { continuation.resume(returning: $0) } }
    }

    private static func label(_ task: URLSessionTask) -> Label? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Label.self, from: Data($0.utf8)) }
    }

    static func stagedURL(_ key: TransferKey, in staging: URL) -> URL {
        staging.appendingPathComponent(key.downloadID, isDirectory: true).appendingPathComponent("\(key.generation)_\(key.segment).seg")
    }

    // MARK: Delegate

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let label = Self.label(downloadTask) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let due: Bool = lock.withLock {
            if let last = lastReport[downloadTask.taskIdentifier], now - last < 0.4 { return false }
            lastReport[downloadTask.taskIdentifier] = now
            return true
        }
        if due { continuation.yield(.progress(label.key, received: totalBytesWritten)) }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // iOS deletes `location` when this method returns, so the file is moved right here.
        guard let label = Self.label(downloadTask) else { return }
        let size = ReelPaths.size(of: location) ?? 0
        if let failure = Self.judge(downloadTask.response as? HTTPURLResponse, size: size, label: label) {
            lock.withLock { outcome[downloadTask.taskIdentifier] = failure }
            return
        }
        let target = Self.stagedURL(label.key, in: staging)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: location, to: target)
            continuation.yield(.finished(label.key, target))
        } catch {
            lock.withLock { outcome[downloadTask.taskIdentifier] = Self.failure(error) }
        }
    }

    /// nil when exactly the requested bytes arrived.
    private static func judge(_ response: HTTPURLResponse?, size: Int64, label: Label) -> TransferFailure? {
        guard let response else { return .wrongContent }
        switch response.statusCode {
        case 200, 206: break
        case 401, 403, 404, 410: return .expired
        case 416: return .fileChanged
        case 429: return .rateLimited
        default: return .server(response.statusCode)
        }
        guard let start = label.start, let end = label.end else {
            return response.statusCode == 200 && (label.total == 0 || size == label.total) ? nil : .wrongContent
        }
        // A 200 here means the server ignored the range and sent the file from the start.
        guard response.statusCode == 206 else { return .wrongContent }
        let header = response.allHeaderFields.first { "\($0.key)".lowercased() == "content-range" }.map { "\($0.value)" }
        guard let range = ContentRange(header), range.start == start else { return .wrongContent }
        if let total = range.total, total != label.total { return .fileChanged }
        return size == end - start ? nil : .network
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let noted: TransferFailure? = lock.withLock {
            lastReport[task.taskIdentifier] = nil
            return outcome.removeValue(forKey: task.taskIdentifier)
        }
        guard let label = Self.label(task) else { return }
        if let noted { continuation.yield(.failed(label.key, noted)) } else if let error { continuation.yield(.failed(label.key, Self.failure(error))) }
    }

    private static func failure(_ error: Error) -> TransferFailure {
        let native = error as NSError
        let underlying = native.userInfo[NSUnderlyingErrorKey] as? NSError
        if [native, underlying].contains(where: { ($0?.domain == NSPOSIXErrorDomain && $0?.code == 28) || ($0?.domain == NSCocoaErrorDomain && $0?.code == 640) }) { return .noSpace }
        guard native.domain == NSURLErrorDomain else { return .network }
        switch native.code {
        case NSURLErrorCancelled: return .cancelled
        case NSURLErrorCannotWriteToFile, NSURLErrorCannotCreateFile: return .noSpace
        default: return .network
        }
    }

    #if os(iOS)
    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { continuation.yield(.caughtUp) }
    #endif
}
