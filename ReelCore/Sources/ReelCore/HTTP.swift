import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPRequest: Sendable {
    public var method = "GET"
    public var url: URL
    public var headers: [String: String] = [:]
    public var body: Data?
    public var timeout: TimeInterval = 30
    /// Stop reading after this many bytes. Used to look at the start of huge files.
    public var bodyLimit: Int?

    public init(_ url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, bodyLimit: Int? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.bodyLimit = bodyLimit
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    /// Keys are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        self.body = body
    }

    var retryAfter: TimeInterval? { headers["retry-after"].flatMap(TimeInterval.init) }
}

/// Sends one request. Redirects are returned, never followed, so that every hop
/// can be validated and no header leaks to another host.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionDataDelegate, @unchecked Sendable {
    private struct Pending {
        var continuation: CheckedContinuation<HTTPResponse, Error>
        var limit: Int?
        var body = Data()
        var response: HTTPURLResponse?
    }

    private var session: URLSession!
    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var native = URLRequest(url: request.url, timeoutInterval: request.timeout)
        native.httpMethod = request.method
        native.httpBody = request.body
        for (name, value) in request.headers { native.setValue(value, forHTTPHeaderField: name) }
        let task = session.dataTask(with: native)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { pending[task.taskIdentifier] = Pending(continuation: continuation, limit: request.bodyLimit) }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private func finish(_ id: Int, error: Error?) {
        guard let entry = lock.withLock({ pending.removeValue(forKey: id) }) else { return }
        guard let response = entry.response, error == nil else {
            entry.continuation.resume(throwing: error ?? URLError(.badServerResponse))
            return
        }
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields { headers["\(key)"] = "\(value)" }
        entry.continuation.resume(returning: HTTPResponse(status: response.statusCode, headers: headers, body: entry.body))
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.withLock { pending[task.taskIdentifier]?.response = response }
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.withLock { pending[dataTask.taskIdentifier]?.response = response as? HTTPURLResponse }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        let reachedLimit: Bool = lock.withLock {
            guard var entry = pending[id] else { return false }
            entry.body.append(data)
            let limit = entry.limit ?? Int.max
            if entry.body.count > limit { entry.body = Data(entry.body.prefix(limit)) }
            let done = entry.body.count >= limit
            pending[id] = entry
            return done
        }
        if reachedLimit {
            finish(id, error: nil)
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A refused redirect may surface as an error on some platforms even though the 3xx response arrived.
        let status = lock.withLock { pending[task.taskIdentifier]?.response?.statusCode } ?? 0
        finish(task.taskIdentifier, error: (300..<400).contains(status) ? nil : error)
    }
}

/// Keeps a client below a requests-per-minute ceiling.
public actor RateLimiter {
    private let limit: Int
    private let window: TimeInterval
    private var stamps: [Date] = []

    public init(limit: Int = 200, window: TimeInterval = 60) {
        self.limit = limit
        self.window = window
    }

    public func wait() async throws {
        while true {
            let now = Date()
            stamps.removeAll { now.timeIntervalSince($0) >= window }
            if stamps.count < limit { stamps.append(now); return }
            let delay = window - now.timeIntervalSince(stamps[0])
            try await Task.sleep(nanoseconds: UInt64(max(0.01, delay) * 1_000_000_000))
        }
    }
}
