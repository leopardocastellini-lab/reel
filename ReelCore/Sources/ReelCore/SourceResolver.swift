import Foundation

/// Private half of a source. Stored in the Keychain and nowhere else.
public struct SourceSecret: Codable, Equatable, Sendable {
    public var url: String
    /// Real-Debrid's stable link, from which fresh download URLs can be made.
    public var stableLink: String?
    public var resolver: ResolverInfo?
    public var filename: String?
    public var size: Int64?

    public init(url: String, stableLink: String? = nil, resolver: ResolverInfo? = nil, filename: String? = nil, size: Int64? = nil) {
        self.url = url
        self.stableLink = stableLink
        self.resolver = resolver
        self.filename = filename
        self.size = size
    }

    /// Recognises the same source without revealing its address.
    public var identity: String {
        if let resolver, let hash = resolver.infoHash {
            return "r:" + Fingerprint.of(Data("\(hash)/\(resolver.fileIndex.map(String.init) ?? resolver.filename ?? "")".utf8))
        }
        return "u:" + Fingerprint.of(Data((stableLink ?? url).utf8))
    }
}

/// A file that exists right now and can be downloaded.
public struct ResolvedFile: Equatable, Sendable {
    public var url: URL
    public var filename: String
    public var size: Int64?
    public var container: MediaContainer
    public var supportsRange: Bool
    public var etag: String?
    /// Hash of the first bytes, to notice when a renewed link leads elsewhere.
    public var headHash: String
    /// The add-on promised a different episode than the one it delivered.
    public var mismatchedName: String?
}

/// One of several files behind the same source.
public struct FileChoice: Identifiable, Equatable, Sendable {
    public var name: String
    public var size: Int64
    public var link: String
    public var id: String { link }
}

public enum ResolveError: Error, Equatable, Sendable {
    case unsupported(LinkKind)
    case link(LinkError)
    /// The add-on answered with a "download failed" style video instead of the file.
    case placeholder(PlaceholderReason)
    /// A web page, API error or other non-video content.
    case notMedia
    case expired
    case tooManyRedirects
    case rateLimited
    case server(Int)
    case network
    case account(RealDebridError)
    case accountMissing
    case needsChoice([FileChoice])

    public var issue: DownloadIssue {
        switch self {
        case .unsupported, .link, .notMedia, .needsChoice: return .notMedia
        case .placeholder(.stillPreparing), .placeholder(.unavailable): return .placeholder
        case .placeholder(.accessDenied): return .accountInvalid
        case .placeholder(.limitReached): return .rateLimited
        case .placeholder(.refused): return .refused
        case .expired, .tooManyRedirects: return .sourceExpired
        case .rateLimited: return .rateLimited
        case .server: return .server
        case .network: return .network
        case .accountMissing: return .accountMissing
        case .account(let error):
            switch error {
            case .invalidToken, .accountLocked, .ipNotAllowed: return .accountInvalid
            case .notPremium: return .accountNotPremium
            case .rateLimited, .trafficExhausted: return .rateLimited
            case .unsupportedLink, .fileUnavailable, .notFound: return .sourceExpired
            case .refused: return .refused
            case .server: return .server
            case .network: return .network
            case .unexpected: return .unknown
            }
        }
    }
}

public enum PlaceholderReason: String, Equatable, Sendable {
    case stillPreparing, unavailable, accessDenied, limitReached, refused

    private static let pattern = Pattern(#"/videos/(downloading|download_failed|failed_[a-z_]+|limits_exceeded|blocked_access)(?:_v\d+)?\.mp4$"#)

    /// Torrentio reports errors by redirecting to small explanatory videos.
    static func detect(_ url: URL) -> PlaceholderReason? {
        guard let name = pattern.first(in: url.path)?.groups[1]?.lowercased() else { return nil }
        switch name {
        case "downloading": return .stillPreparing
        case "failed_access", "blocked_access": return .accessDenied
        case "limits_exceeded": return .limitReached
        case "failed_infringement": return .refused
        default: return .unavailable
        }
    }
}

/// Turns a shared link, or a source saved days ago, into a file that can be downloaded now.
public struct SourceResolver: Sendable {
    public let transport: HTTPTransport
    public let realDebrid: RealDebridClient?
    public let policy: LinkPolicy
    static let probeBytes = 4096
    private static let userAgent = "Reel/1.0"

    public init(transport: HTTPTransport, realDebrid: RealDebridClient?, policy: LinkPolicy = .standard) {
        self.transport = transport
        self.realDebrid = realDebrid
        self.policy = policy
    }

    // MARK: Entry points

    public func resolve(_ link: IncomingLink) async throws -> (file: ResolvedFile, secret: SourceSecret) {
        guard link.kind.isImportable else { throw ResolveError.unsupported(link.kind) }
        let url = try validated(link.url)
        var secret = SourceSecret(url: url.absoluteString)
        if case .resolver(let info) = link.kind { secret.resolver = info }
        if link.kind == .realDebridLink { secret.stableLink = url.absoluteString }
        return try await resolve(secret, isNew: true)
    }

    /// Regenerates a download URL. Tries the most durable reference first and
    /// reports the most useful error when nothing works.
    public func resolve(_ secret: SourceSecret, isNew: Bool = false) async throws -> (file: ResolvedFile, secret: SourceSecret) {
        var failure: ResolveError?
        func attempt(_ step: () async throws -> (ResolvedFile, SourceSecret)?) async throws -> (ResolvedFile, SourceSecret)? {
            do { return try await step() } catch is CancellationError { throw CancellationError() } catch let error as ResolveError {
                // Being offline makes every other route fail as well.
                if error == .network { throw error }
                if case .needsChoice = error { throw error }
                failure = Self.moreUseful(failure, error)
                return nil
            }
        }

        if secret.stableLink != nil, let result = try await attempt({ try await unrestrict(secret) }) { return result }
        if let result = try await attempt({ try await follow(secret) }) { return result }
        if !isNew, let result = try await attempt({ try await searchAccount(secret) }) { return result }
        throw failure ?? .expired
    }

    /// Uses a file the person picked after `needsChoice`.
    public func resolve(_ choice: FileChoice, from secret: SourceSecret) async throws -> (file: ResolvedFile, secret: SourceSecret) {
        var secret = secret
        secret.stableLink = choice.link
        secret.filename = (choice.name as NSString).lastPathComponent
        secret.size = choice.size
        guard let result = try await unrestrict(secret) else { throw ResolveError.accountMissing }
        return result
    }

    private static func moreUseful(_ old: ResolveError?, _ new: ResolveError) -> ResolveError {
        guard let old else { return new }
        func rank(_ error: ResolveError) -> Int {
            switch error {
            case .account(.invalidToken), .account(.notPremium), .account(.accountLocked): return 5
            case .placeholder, .rateLimited, .account: return 4
            case .server: return 3
            case .accountMissing: return 2
            case .expired: return 1
            default: return 0
            }
        }
        return rank(new) > rank(old) ? new : old
    }

    // MARK: Strategies

    private func unrestrict(_ secret: SourceSecret) async throws -> (ResolvedFile, SourceSecret)? {
        guard let link = secret.stableLink else { return nil }
        guard let realDebrid else { throw ResolveError.accountMissing }
        let file = try await account { try await realDebrid.unrestrict(link) }
        guard let url = URL(string: file.download) else { throw ResolveError.notMedia }
        var secret = secret
        let resolved = try await probe(url, expectedName: file.filename)
        secret.filename = resolved.filename
        secret.size = resolved.size ?? file.filesize
        return (resolved, secret)
    }

    private func follow(_ secret: SourceSecret) async throws -> (ResolvedFile, SourceSecret)? {
        guard let url = URL(string: secret.url) else { throw ResolveError.link(.malformed) }
        if LinkParser.classify(url).kind == .realDebridLink { return nil } // Only useful once unrestricted.
        var secret = secret
        let resolved: ResolvedFile
        do { resolved = try await probe(url, expectedName: secret.resolver?.filename ?? secret.filename) } catch ResolveError.notMedia where secret.stableLink == nil {
            // A web page may still be a file host that Real-Debrid understands. Ask before assuming.
            guard let realDebrid, let check = try? await realDebrid.check(secret.url), check.supported == 1 else { throw ResolveError.notMedia }
            secret.stableLink = secret.url
            return try await unrestrict(secret)
        }
        secret.filename = resolved.filename
        secret.size = resolved.size
        // A download URL dies within days; remember the stable link behind it.
        if secret.stableLink == nil, LinkParser.classify(resolved.url).kind == .realDebridDownload {
            secret.stableLink = await stableLink(for: resolved)
        }
        return (resolved, secret)
    }

    private func stableLink(for file: ResolvedFile) async -> String? {
        guard let realDebrid, let recent = try? await realDebrid.downloads(limit: 100) else { return nil }
        return (recent.first { $0.download == file.url.absoluteString }
            ?? recent.first { $0.filename == file.filename && $0.filesize == file.size })?.link
    }

    /// Looks for the file among those already in the person's own account.
    private func searchAccount(_ secret: SourceSecret) async throws -> (ResolvedFile, SourceSecret)? {
        guard let realDebrid else {
            let relatesToAccount = secret.resolver != nil || LinkParser.classify(URL(string: secret.url) ?? URL(fileURLWithPath: "/")).kind == .realDebridDownload
            if relatesToAccount { throw ResolveError.accountMissing }
            return nil
        }
        if let name = secret.filename {
            for page in 1...3 {
                let files = try await account { try await realDebrid.downloads(page: page, limit: 100) }
                if let match = files.first(where: { $0.filename == name && (secret.size == nil || $0.filesize == secret.size) && $0.link != nil }) {
                    var found = secret
                    found.stableLink = match.link
                    return try await unrestrict(found)
                }
                if files.count < 100 { break }
            }
        }
        guard let hash = secret.resolver?.infoHash else { return nil }
        for page in 1...5 {
            let torrents = try await account { try await realDebrid.torrents(page: page, limit: 100) }
            if let match = torrents.first(where: { $0.hash.lowercased() == hash && $0.status == "downloaded" }) {
                let details = try await account { try await realDebrid.torrent(match.id) }
                var found = secret
                found.stableLink = try Self.choose(from: details, secret: secret)
                return try await unrestrict(found)
            }
            if torrents.count < 100 { break }
        }
        return nil
    }

    /// Links are listed in the order of the selected files.
    static func choose(from torrent: RealDebridTorrent, secret: SourceSecret) throws -> String {
        let selected = (torrent.files ?? []).filter { $0.selected == 1 }
        guard selected.count == torrent.links.count else {
            // Packed into an archive or split: there is no single video file to offer.
            if torrent.links.count == 1, selected.count <= 1 { return torrent.links[0] }
            throw ResolveError.expired
        }
        let pairs = Array(zip(selected, torrent.links)).filter { LinkParser.isVideoName($0.0.path) }
        if let name = secret.filename ?? secret.resolver?.filename,
           let match = pairs.first(where: { ($0.0.path as NSString).lastPathComponent == name }) { return match.1 }
        if let size = secret.size, let match = pairs.first(where: { $0.0.bytes == size }) { return match.1 }
        // Add-ons count files from 0, Real-Debrid from 1.
        if let index = secret.resolver?.fileIndex, let match = pairs.first(where: { $0.0.id == index + 1 }) { return match.1 }
        if pairs.count == 1 { return pairs[0].1 }
        guard !pairs.isEmpty else { throw ResolveError.expired }
        throw ResolveError.needsChoice(pairs.map { FileChoice(name: ($0.0.path as NSString).lastPathComponent, size: $0.0.bytes, link: $0.1) })
    }

    private func account<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as RealDebridError {
            if error == .network { throw ResolveError.network }
            throw ResolveError.account(error)
        }
    }

    private func validated(_ url: URL) throws -> URL {
        do { return try policy.validate(url) } catch let error as LinkError { throw ResolveError.link(error) }
    }

    // MARK: Probing

    /// Requests the first bytes, following redirects one validated hop at a time,
    /// and proves the target is a video before anything is saved.
    public func probe(_ start: URL, expectedName: String? = nil) async throws -> ResolvedFile {
        var url = try validated(start)
        for _ in 0..<8 {
            if let reason = PlaceholderReason.detect(url) { throw ResolveError.placeholder(reason) }
            var request = HTTPRequest(url, headers: [
                "Range": "bytes=0-\(Self.probeBytes - 1)", "Accept": "*/*", "Accept-Encoding": "identity", "User-Agent": Self.userAgent,
            ], bodyLimit: Self.probeBytes)
            request.timeout = 45 // Resolvers may take a while to prepare a file.
            let response = try await send(request)
            switch response.status {
            case 301, 302, 303, 307, 308:
                guard let location = response.headers["location"], let next = URL(string: location, relativeTo: url)?.absoluteURL else { throw ResolveError.server(response.status) }
                url = try validated(next)
            case 200, 206: return try describe(response, at: url, expectedName: expectedName)
            case 401, 403, 404, 410, 416: throw ResolveError.expired
            case 429: throw ResolveError.rateLimited
            default: throw ResolveError.server(response.status)
            }
        }
        throw ResolveError.tooManyRedirects
    }

    /// Reads a small range, to compare a renewed link with data already on disk.
    public func read(_ url: URL, range: Range<Int64>) async throws -> Data {
        let response = try await send(HTTPRequest(try validated(url), headers: [
            "Range": "bytes=\(range.lowerBound)-\(range.upperBound - 1)", "Accept-Encoding": "identity", "User-Agent": Self.userAgent,
        ], bodyLimit: Int(range.count)))
        guard response.status == 206 else { throw ResolveError.server(response.status) }
        return response.body
    }

    private func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        for attempt in 1...3 {
            do {
                let response = try await transport.send(request)
                if response.status >= 500, attempt < 3 { try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000); continue }
                return response
            } catch is CancellationError { throw CancellationError() } catch {
                if attempt == 3 { throw ResolveError.network }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
            }
        }
        throw ResolveError.network
    }

    private func describe(_ response: HTTPResponse, at url: URL, expectedName: String?) throws -> ResolvedFile {
        let type = response.headers["content-type"]?.lowercased() ?? ""
        guard !type.hasPrefix("text/"), !type.contains("json"), !type.contains("xml"), !type.contains("mpegurl"),
              let container = MediaContainer.detect(response.body) else { throw ResolveError.notMedia }
        let supportsRange = response.status == 206
        let size = supportsRange ? ContentRange(response.headers["content-range"])?.total : response.headers["content-length"].flatMap(Int64.init)
        let actual = Self.dispositionName(response.headers["content-disposition"]) ?? LinkParser.filename(in: url)
        var name = actual ?? expectedName ?? "Video.\(container.preferredExtension)"
        if !LinkParser.isVideoName(name) { name += ".\(container.preferredExtension)" }
        var mismatch: String?
        if let actual, let expectedName, actual != expectedName {
            let (got, wanted) = (ReleaseName.parse(actual), ReleaseName.parse(expectedName))
            if wanted.isEpisode, got.isEpisode, got.season != wanted.season || got.episode != wanted.episode { mismatch = expectedName }
        }
        return ResolvedFile(url: url, filename: name, size: size, container: container, supportsRange: supportsRange,
                            etag: response.headers["etag"], headHash: Fingerprint.of(response.body), mismatchedName: mismatch)
    }

    static func dispositionName(_ header: String?) -> String? {
        guard let header else { return nil }
        if let encoded = Pattern(#"filename\*\s*=\s*[\w\-]+'[^']*'([^;]+)"#).first(in: header)?.groups[1], let name = encoded.removingPercentEncoding { return safe(name) }
        if let plain = Pattern(#"filename\s*=\s*"?([^";]+)"?"#).first(in: header)?.groups[1] { return safe(plain) }
        return nil
    }

    private static func safe(_ name: String) -> String? {
        let last = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent.trimmingCharacters(in: .whitespaces)
        return last.isEmpty || last == "/" ? nil : last
    }
}

/// `Content-Range: bytes 0-4095/123456`
public struct ContentRange: Equatable, Sendable {
    public var start: Int64
    public var end: Int64
    public var total: Int64?

    private static let pattern = Pattern(#"^bytes\s+(\d+)-(\d+)/(\d+|\*)$"#)

    public init?(_ header: String?) {
        guard let header, let match = Self.pattern.first(in: header.trimmingCharacters(in: .whitespaces)),
              let start = match.groups[1].flatMap(Int64.init), let end = match.groups[2].flatMap(Int64.init), end >= start else { return nil }
        self.start = start
        self.end = end
        total = match.groups[3].flatMap(Int64.init)
    }
}
