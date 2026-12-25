import Foundation

/// What a shared link actually is. Stremio can hand over several very different
/// things, and only some of them lead to a file that can be stored offline.
public enum LinkKind: Equatable, Sendable {
    /// A URL whose path already names a video file.
    case directFile
    /// A temporary, signed Real-Debrid download URL.
    case realDebridDownload
    /// A stable Real-Debrid link (`real-debrid.com/d/…`) that must be unrestricted first.
    case realDebridLink
    /// An add-on URL that redirects to the real file when requested.
    case resolver(ResolverInfo)
    /// HTTPS, but nothing in the URL says what it is. Must be probed.
    case unknown
    /// A Stremio title page. Names a film or episode, but contains no video.
    case stremioPage(StremioReference)
    /// A stream served by Stremio's own engine on the device. Not downloadable.
    case stremioLocalServer
    case magnet
    case playlist

    /// Whether resolving this link can possibly yield a downloadable file.
    public var isImportable: Bool {
        switch self {
        case .directFile, .realDebridDownload, .realDebridLink, .resolver, .unknown: return true
        case .stremioPage, .stremioLocalServer, .magnet, .playlist: return false
        }
    }
}

/// Parsed from `/resolve/{service}/{key}/{infoHash}/{entry}/{index}/{filename}`.
/// The account key in the URL is deliberately not kept here.
public struct ResolverInfo: Equatable, Sendable, Codable {
    public var service: String
    public var infoHash: String?
    public var fileIndex: Int?
    public var filename: String?

    public init(service: String, infoHash: String? = nil, fileIndex: Int? = nil, filename: String? = nil) {
        self.service = service
        self.infoHash = infoHash
        self.fileIndex = fileIndex
        self.filename = filename
    }
}

public struct StremioReference: Equatable, Sendable {
    public var type: String?
    public var imdbID: String?
    public var season: Int?
    public var episode: Int?
}

public struct IncomingLink: Equatable, Sendable {
    public let url: URL
    public let kind: LinkKind
    /// Best filename guess available without touching the network.
    public let suggestedName: String?

    public init(url: URL, kind: LinkKind, suggestedName: String?) {
        self.url = url
        self.kind = kind
        self.suggestedName = suggestedName
    }
}

public enum LinkError: Error, Equatable, Sendable {
    case noLinkFound
    case insecure
    case privateAddress
    case containsCredentials
    case malformed
}

/// Decides which addresses Reel is willing to contact. Applied to the shared
/// link and again to every redirect.
public struct LinkPolicy: Sendable {
    /// Only for automated tests against a server on this machine.
    public var allowLoopback: Bool
    public init(allowLoopback: Bool = false) { self.allowLoopback = allowLoopback }

    public static let standard = LinkPolicy()

    public func validate(_ url: URL) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else { throw LinkError.malformed }
        guard components.user == nil, components.password == nil else { throw LinkError.containsCredentials }
        if Self.isLoopback(host) {
            guard allowLoopback, scheme == "http" || scheme == "https" else { throw LinkError.privateAddress }
            return url
        }
        guard !Self.isPrivate(host) else { throw LinkError.privateAddress }
        switch scheme {
        case "https": return url
        case "http":
            // Never fetch media or credentials in clear text; most hosts also answer on HTTPS.
            guard components.port == nil || components.port == 80 else { throw LinkError.insecure }
            components.scheme = "https"
            components.port = nil
            guard let upgraded = components.url else { throw LinkError.malformed }
            return upgraded
        default: throw LinkError.insecure
        }
    }

    static func isLoopback(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "localhost" || bare.hasSuffix(".localhost") || bare == "::1" || bare.hasPrefix("127.")
    }

    static func isPrivate(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if isLoopback(bare) || bare.hasSuffix(".local") || bare.hasSuffix(".internal") || bare.hasSuffix(".lan") { return true }
        if bare.contains(":") { // IPv6 literal
            if bare == "::" || bare.hasPrefix("fe8") || bare.hasPrefix("fe9") || bare.hasPrefix("fea") || bare.hasPrefix("feb") { return true }
            if bare.hasPrefix("fc") || bare.hasPrefix("fd") { return true }
            if bare.contains("::ffff:"), let last = bare.split(separator: ":").last { return last.contains(".") ? isPrivate(String(last)) : true }
            return false
        }
        let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
        // Purely numeric hosts such as "2130706433" or "0x7f.1" are alternative spellings of IPv4 addresses.
        if parts.allSatisfy({ part in !part.isEmpty && (part.allSatisfy(\.isNumber) || part.hasPrefix("0x")) }) {
            let octets = parts.compactMap { UInt8($0) }
            guard octets.count == 4, parts.count == 4, !parts.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) else { return true }
            switch (octets[0], octets[1]) {
            case (0, _), (10, _), (127, _), (169, 254), (192, 168): return true
            case (172, 16...31), (100, 64...127): return true
            case (224...255, _): return true
            default: return false
            }
        }
        return !bare.contains(".")
    }
}

public enum LinkParser {
    static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "ts", "m2ts", "mts", "webm", "wmv", "mpg", "mpeg", "flv", "ogv", "3gp", "divx",
    ]
    private static let urlPattern = Pattern(#"[a-z][a-z0-9+.\-]*://[^\s<>"']+|magnet:\?[^\s<>"']+"#)
    private static let imdb = Pattern(#"\btt\d{6,10}\b"#)
    private static let infoHash = Pattern(#"^([a-f0-9]{40}|[a-z2-7]{32})$"#)
    private static let services: Set<String> = [
        "realdebrid", "real-debrid", "premiumize", "alldebrid", "debridlink", "easydebrid", "torbox", "offcloud", "putio",
    ]

    /// Finds the first usable link in shared text and works out what it is.
    public static func parse(_ text: String) throws -> IncomingLink {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = urlPattern.all(in: trimmed).compactMap { url(from: String(trimmed[$0.range])) }
        let links = candidates.map { classify(unwrap($0)) }
        // Shared text often mixes a title page with the actual stream; prefer the stream.
        guard let best = links.first(where: { $0.kind.isImportable }) ?? links.first else { throw LinkError.noLinkFound }
        return best
    }

    private static func url(from raw: String) -> URL? {
        var text = raw
        while let last = text.last, ".,;:!?".contains(last) || (last == ")" && !text.contains("(")) || (last == "]" && !text.contains("[")) {
            text.removeLast()
        }
        return URL(string: text)
    }

    /// Stremio wraps streams in the URL scheme of the selected external player.
    /// Unwrapping them lets Reel accept those hand-offs directly.
    static func unwrap(_ url: URL, depth: Int = 0) -> URL {
        guard depth < 3, let scheme = url.scheme?.lowercased() else { return url }
        switch scheme {
        case "reel", "open-vidhub", "infuse", "vlc-x-callback":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let value = items.first(where: { $0.name == "url" })?.value,
                  let inner = URL(string: value) else { return url }
            return unwrap(inner, depth: depth + 1)
        case "outplayer", "vlc":
            let rest = url.absoluteString.dropFirst(scheme.count + 3)
            let text = rest.lowercased().hasPrefix("http") && rest.contains("://") ? String(rest) : "https://\(rest)"
            return URL(string: text).map { unwrap($0, depth: depth + 1) } ?? url
        default: return url
        }
    }

    static func classify(_ url: URL) -> IncomingLink {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let name = filename(in: url)
        func link(_ kind: LinkKind, _ suggested: String? = nil) -> IncomingLink {
            IncomingLink(url: url, kind: kind, suggestedName: suggested ?? name)
        }

        if scheme == "magnet" { return link(.magnet) }
        if scheme == "stremio" || ["web.stremio.com", "app.strem.io", "www.strem.io", "strem.io", "www.stremio.com", "stremio.com"].contains(host) {
            return IncomingLink(url: url, kind: .stremioPage(stremioReference(url)), suggestedName: nil)
        }
        let components = url.pathComponents.filter { $0 != "/" }
        // Classified before the loopback check so the message can say what the link was.
        if LinkPolicy.isLoopback(host), url.port == 11470 || url.port == 12470 { return link(.stremioLocalServer) }
        if let info = resolverInfo(components) { return link(.resolver(info), info.filename) }
        if host == "real-debrid.com" || host == "www.real-debrid.com" { return IncomingLink(url: url, kind: .realDebridLink, suggestedName: nil) }
        if host.hasSuffix(".real-debrid.com"), host != "api.real-debrid.com", host != "app.real-debrid.com" { return link(.realDebridDownload) }
        let ext = url.pathExtension.lowercased()
        if ["m3u8", "m3u", "mpd"].contains(ext) { return link(.playlist) }
        if videoExtensions.contains(ext) { return link(.directFile) }
        return link(.unknown)
    }

    private static func resolverInfo(_ components: [String]) -> ResolverInfo? {
        guard let start = components.firstIndex(where: { $0.lowercased() == "resolve" }), components.count > start + 2 else { return nil }
        let service = components[start + 1].lowercased()
        guard services.contains(service) else { return nil }
        let rest = Array(components[(start + 2)...]) // key, infoHash, entry, index, filename
        var info = ResolverInfo(service: service.replacingOccurrences(of: "-", with: ""))
        if let position = rest.firstIndex(where: { infoHash.matches($0) && $0 != rest.first }) {
            info.infoHash = rest[position].lowercased()
            if rest.count > position + 2 { info.fileIndex = Int(rest[position + 2]) }
        }
        if let last = rest.last, isVideoName(last) { info.filename = last }
        return info
    }

    private static func stremioReference(_ url: URL) -> StremioReference {
        let text = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        var reference = StremioReference()
        if text.contains("/movie/") { reference.type = "movie" } else if text.contains("/series/") { reference.type = "series" }
        reference.imdbID = imdb.first(in: text)?.groups[0]
        if let match = Pattern(#"tt\d{6,10}:(\d{1,3}):(\d{1,4})"#).first(in: text) {
            reference.season = match.int(1)
            reference.episode = match.int(2)
        }
        return reference
    }

    static func isVideoName(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func filename(in url: URL) -> String? {
        if isVideoName(url.lastPathComponent) { return url.lastPathComponent }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { ["filename", "file", "name", "title"].contains($0.name.lowercased()) && isVideoName($0.value ?? "") }?.value
    }
}
