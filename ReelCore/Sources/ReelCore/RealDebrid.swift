import Foundation

public enum RealDebridError: Error, Equatable, Sendable {
    case invalidToken
    case accountLocked
    case notPremium
    case rateLimited(retryAfter: TimeInterval?)
    case unsupportedLink
    case fileUnavailable
    case trafficExhausted
    case ipNotAllowed
    /// Real-Debrid declines to serve this file.
    case refused
    case notFound
    case server(Int)
    case network
    case unexpected(code: Int?)
}

public struct RealDebridAccount: Codable, Equatable, Sendable {
    public var username: String
    public var type: String
    public var premium: Int?
    public var expiration: String?

    public var isPremium: Bool { type == "premium" }
    public var expirationDate: Date? {
        guard let expiration else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: expiration) ?? ISO8601DateFormatter().date(from: expiration)
    }
}

public struct RealDebridFile: Codable, Equatable, Sendable {
    public var id: String
    public var filename: String
    public var filesize: Int64?
    /// Stable link that can be unrestricted again later.
    public var link: String?
    /// Temporary direct URL.
    public var download: String
}

public struct RealDebridCheck: Codable, Equatable, Sendable {
    public var filename: String?
    public var filesize: Int64?
    public var supported: Int?
}

public struct RealDebridTorrent: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public var id: Int
        public var path: String
        public var bytes: Int64
        public var selected: Int
    }
    public var id: String
    public var filename: String
    public var hash: String
    public var status: String
    public var links: [String]
    public var files: [File]?
}

/// The parts of the Real-Debrid REST API that Reel uses. It only reads the
/// account and unrestricts links; nothing here adds or deletes remote content.
public struct RealDebridClient: Sendable {
    private let token: String
    private let transport: HTTPTransport
    private let base: URL
    private let limiter: RateLimiter
    private let retryDelay: TimeInterval

    public static let sharedLimiter = RateLimiter()

    public init(token: String, transport: HTTPTransport, base: URL = URL(string: "https://api.real-debrid.com/rest/1.0/")!,
                limiter: RateLimiter = RealDebridClient.sharedLimiter, retryDelay: TimeInterval = 1.5) {
        self.token = token
        self.transport = transport
        self.base = base
        self.limiter = limiter
        self.retryDelay = retryDelay
    }

    public func account() async throws -> RealDebridAccount { try await decode(call("user")) }

    /// Asks whether Real-Debrid can handle a link at all. Needs no authentication, so the token is not sent.
    public func check(_ link: String) async throws -> RealDebridCheck {
        try await decode(call("unrestrict/check", form: ["link": link], authenticated: false))
    }

    public func unrestrict(_ link: String) async throws -> RealDebridFile { try await decode(call("unrestrict/link", form: ["link": link])) }

    public func downloads(page: Int = 1, limit: Int = 100) async throws -> [RealDebridFile] {
        try await decodeList(call("downloads", query: ["page": "\(page)", "limit": "\(limit)"]))
    }

    public func torrents(page: Int = 1, limit: Int = 100) async throws -> [RealDebridTorrent] {
        try await decodeList(call("torrents", query: ["page": "\(page)", "limit": "\(limit)"]))
    }

    public func torrent(_ id: String) async throws -> RealDebridTorrent { try await decode(call("torrents/info/\(id)")) }

    // MARK: Plumbing

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw RealDebridError.unexpected(code: nil) }
    }

    /// Empty lists arrive as "204 No Content".
    private func decodeList<T: Decodable>(_ data: Data) throws -> [T] { data.isEmpty ? [] : try decode(data) }

    private func call(_ path: String, query: [String: String] = [:], form: [String: String]? = nil, authenticated: Bool = true) async throws -> Data {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = HTTPRequest(components.url!)
        if authenticated { request.headers["Authorization"] = "Bearer \(token)" }
        if let form {
            request.method = "POST"
            request.headers["Content-Type"] = "application/x-www-form-urlencoded"
            request.body = Data(form.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&").utf8)
        }
        var attempt = 0
        while true {
            attempt += 1
            try await limiter.wait()
            let response: HTTPResponse
            do { response = try await transport.send(request) } catch is CancellationError { throw CancellationError() } catch {
                if attempt < 3 { try await pause(attempt); continue }
                throw RealDebridError.network
            }
            if (200..<300).contains(response.status) { return response.body }
            let error = Self.error(for: response)
            // Refused requests count against the limit too, so 429 is retried once and only after waiting.
            switch error {
            case .server where attempt < 3: try await pause(attempt)
            case .rateLimited(let after) where attempt < 2 && (after ?? 0) <= 15: try await pause(attempt, atLeast: after ?? 5)
            default: throw error
            }
        }
    }

    private func pause(_ attempt: Int, atLeast minimum: TimeInterval = 0) async throws {
        let delay = retryDelay == 0 ? 0 : max(minimum, retryDelay * Double(attempt))
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }

    static func error(for response: HTTPResponse) -> RealDebridError {
        let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
        let code = (object?["error_code"] as? NSNumber)?.intValue
        // Numeric codes from https://api.real-debrid.com ("List of numeric error codes").
        switch code {
        case 8, 10, 11, 12, 13: return .invalidToken
        case 14, 15: return .accountLocked
        case 9, 20: return .notPremium
        case 5, 34: return .rateLimited(retryAfter: response.retryAfter)
        case 16, 28: return .unsupportedLink
        case 6, 17, 19, 25: return .server(response.status)
        case 7: return .notFound
        case 24: return .fileUnavailable
        case 18, 21, 23, 36: return .trafficExhausted
        case 22: return .ipNotAllowed
        case 35: return .refused
        default: break
        }
        switch response.status {
        case 401: return .invalidToken
        case 403: return .accountLocked
        case 404: return .notFound
        case 429: return .rateLimited(retryAfter: response.retryAfter)
        case 503 where object != nil: return .fileUnavailable
        case 500...: return .server(response.status)
        default: return .unexpected(code: code ?? response.status)
        }
    }

    static func formEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }
}
