import XCTest
@testable import ReelCore

final class RealDebridTests: XCTestCase {
    private func client(_ transport: MockTransport) -> RealDebridClient {
        RealDebridClient(token: "SYNTHETIC-TOKEN", transport: transport, limiter: RateLimiter(limit: 1000), retryDelay: 0)
    }

    func testAccount() async throws {
        let transport = MockTransport { _ in json(#"{"id":1,"username":"synthetic","email":"a@example.com","type":"premium","premium":100,"expiration":"2030-01-01T00:00:00.000Z"}"#) }
        let account = try await client(transport).account()
        XCTAssertTrue(account.isPremium)
        XCTAssertNotNil(account.expirationDate)
        XCTAssertEqual(transport.requests[0].headers["Authorization"], "Bearer SYNTHETIC-TOKEN")
        XCTAssertFalse(transport.requests[0].url.absoluteString.contains("SYNTHETIC-TOKEN"))
    }

    func testErrorCodes() async {
        let cases: [(Int, String, RealDebridError)] = [
            (401, #"{"error":"bad_token","error_code":8}"#, .invalidToken), (403, #"{"error":"permission_denied","error_code":9}"#, .notPremium), (403, #"{"error":"locked","error_code":14}"#, .accountLocked),
            (503, #"{"error":"unsupported","error_code":16}"#, .unsupportedLink), (503, #"{"error":"unavailable","error_code":24}"#, .fileUnavailable), (403, #"{"error":"x","error_code":35}"#, .refused),
            (403, #"{"error":"x","error_code":22}"#, .ipNotAllowed), (503, #"{"error":"x","error_code":36}"#, .trafficExhausted), (404, "", .notFound), (401, "<html>", .invalidToken), (500, "oops", .server(500)),
        ]
        for (status, body, expected) in cases {
            let transport = MockTransport { _ in json(body, status: status) }
            do { _ = try await client(transport).account(); XCTFail("expected \(expected)") } catch { XCTAssertEqual(error as? RealDebridError, expected) }
        }
    }

    func testRetriesServerErrorsButNotBadTokens() async {
        let failing = MockTransport { _ in json("", status: 502) }
        _ = try? await client(failing).account()
        XCTAssertEqual(failing.requests.count, 3)
        let denied = MockTransport { _ in json(#"{"error_code":8}"#, status: 401) }
        _ = try? await client(denied).account()
        XCTAssertEqual(denied.requests.count, 1)
    }

    func testNetworkFailureAndGarbage() async {
        do { _ = try await client(MockTransport { _ in throw URLError(.notConnectedToInternet) }).account(); XCTFail() } catch { XCTAssertEqual(error as? RealDebridError, .network) }
        do { _ = try await client(MockTransport { _ in json("<html>maintenance</html>") }).account(); XCTFail() } catch { XCTAssertEqual(error as? RealDebridError, .unexpected(code: nil)) }
    }

    func testEmptyListAndFormEncoding() async throws {
        let transport = MockTransport { request in request.url.path.hasSuffix("downloads") ? HTTPResponse(status: 204) : json(#"{"id":"1","filename":"a.mkv","filesize":5,"link":"l","download":"https://x.example/a.mkv"}"#) }
        let list = try await client(transport).downloads()
        XCTAssertEqual(list, [])
        _ = try await client(transport).unrestrict("https://h.example/?a=1&b=2+3")
        XCTAssertEqual(String(decoding: transport.requests[1].body!, as: UTF8.self), "link=https%3A%2F%2Fh.example%2F%3Fa%3D1%26b%3D2%2B3")
    }

    func testRateLimiterDelays() async throws {
        let limiter = RateLimiter(limit: 2, window: 0.3)
        let start = Date()
        for _ in 0..<3 { try await limiter.wait() }
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.25)
    }
}

final class ResolverTests: XCTestCase {
    private let infoHash = String(repeating: "a", count: 40)

    private func resolver(token: Bool = false, _ answer: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) -> (SourceResolver, MockTransport) {
        let transport = MockTransport(answer)
        let client = token ? RealDebridClient(token: "SYNTHETIC-TOKEN", transport: transport, limiter: RateLimiter(limit: 1000), retryDelay: 0) : nil
        return (SourceResolver(transport: transport, realDebrid: client), transport)
    }

    private func expect(_ expected: ResolveError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("expected \(expected)", file: file, line: line) } catch { XCTAssertEqual(error as? ResolveError, expected, file: file, line: line) }
    }

    func testDirectFileDoesNotTouchRealDebrid() async throws {
        let (resolver, transport) = resolver(token: true) { _ in mediaResponse(total: 5000) }
        let result = try await resolver.resolve(LinkParser.parse("https://cdn.example.com/Film.2024.mkv"))
        XCTAssertEqual(result.file.size, 5000)
        XCTAssertTrue(result.file.supportsRange)
        XCTAssertEqual(result.file.filename, "Film.2024.mkv")
        XCTAssertEqual(transport.requests.map(\.url.host), ["cdn.example.com"])
        XCTAssertNil(transport.requests[0].headers["Authorization"])
    }

    func testResolverRedirectKeepsStableLinkAndLeaksNothing() async throws {
        let direct = "https://1.download.real-debrid.com/d/TEMP/Film.2024.mkv"
        let (resolver, transport) = resolver(token: true) { request in
            switch request.url.host {
            case "addon.example": return HTTPResponse(status: 302, headers: ["Location": direct])
            case "api.real-debrid.com": return json(#"[{"id":"1","filename":"Film.2024.mkv","filesize":1000,"link":"https://real-debrid.com/d/STABLE","download":"\#(direct)"}]"#)
            default: return mediaResponse()
            }
        }
        let result = try await resolver.resolve(LinkParser.parse("https://addon.example/resolve/realdebrid/KEY/\(infoHash)/null/0/Film.2024.mkv"))
        XCTAssertEqual(result.secret.stableLink, "https://real-debrid.com/d/STABLE")
        for request in transport.requests where request.url.host != "api.real-debrid.com" { XCTAssertNil(request.headers["Authorization"]) }
    }

    func testRedirectsAreValidated() async {
        let (resolver, _) = resolver { request in request.url.host == "a.example" ? HTTPResponse(status: 302, headers: ["Location": "https://192.168.1.1/admin.mkv"]) : mediaResponse() }
        await expect(.link(.privateAddress)) { _ = try await resolver.resolve(LinkParser.parse("https://a.example/x.mkv")) }
        let (looping, _) = self.resolver { _ in HTTPResponse(status: 302, headers: ["Location": "/again.mkv"]) }
        await expect(.tooManyRedirects) { _ = try await looping.resolve(LinkParser.parse("https://a.example/x.mkv")) }
    }

    func testErrorPagesAreNotVideos() async {
        for response in [HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>".utf8)), json(#"{"error":1}"#),
                         HTTPResponse(status: 200, headers: ["Content-Type": "video/mp4"], body: Data("<!DOCTYPE html><html><body>Hello there".utf8)), HTTPResponse(status: 200, headers: ["Content-Type": "video/mp4"])] {
            let (resolver, _) = resolver { _ in response }
            await expect(.notMedia) { _ = try await resolver.resolve(LinkParser.parse("https://a.example/x.mkv")) }
        }
    }

    func testPlaceholderVideosAreRecognised() async {
        for (name, reason) in [("download_failed_v3", PlaceholderReason.unavailable), ("downloading_v3", .stillPreparing), ("failed_access_v3", .accessDenied), ("limits_exceeded_v2", .limitReached), ("failed_infringement_v3", .refused)] {
            let (resolver, _) = resolver { request in
                request.url.path.hasPrefix("/videos") ? mediaResponse() : HTTPResponse(status: 302, headers: ["Location": "https://addon.example/videos/\(name).mp4"])
            }
            await expect(.placeholder(reason)) { _ = try await resolver.resolve(LinkParser.parse("https://addon.example/resolve/realdebrid/KEY/\(infoHash)/null/0/Film.mkv")) }
        }
    }

    func testStatusesMapToClearErrors() async {
        for (status, expected) in [(404, ResolveError.expired), (410, .expired), (403, .expired), (429, .rateLimited), (418, .server(418))] {
            let (resolver, _) = resolver { _ in HTTPResponse(status: status) }
            await expect(expected) { _ = try await resolver.resolve(LinkParser.parse("https://a.example/x.mkv")) }
        }
        let (offline, _) = resolver { _ in throw URLError(.notConnectedToInternet) }
        await expect(.network) { _ = try await offline.resolve(LinkParser.parse("https://a.example/x.mkv")) }
    }

    func testUnsupportedLinksFailBeforeAnyRequest() async {
        let (resolver, transport) = resolver { _ in mediaResponse() }
        await expect(.unsupported(.magnet)) { _ = try await resolver.resolve(LinkParser.parse("magnet:?xt=urn:btih:\(infoHash)")) }
        await expect(.unsupported(.stremioLocalServer)) { _ = try await resolver.resolve(LinkParser.parse("http://127.0.0.1:11470/x/0")) }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testHosterPageGoesThroughRealDebridOnlyWhenSupported() async throws {
        let (resolver, transport) = resolver(token: true) { request in
            if request.url.path.hasSuffix("unrestrict/check") { return json(#"{"host":"h","supported":1}"#) }
            if request.url.path.hasSuffix("unrestrict/link") { return json(#"{"id":"1","filename":"Film.mkv","filesize":1000,"link":"https://host.example/abc","download":"https://1.download.real-debrid.com/d/T/Film.mkv"}"#) }
            if request.url.host == "host.example" { return HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>".utf8)) }
            return mediaResponse()
        }
        let result = try await resolver.resolve(LinkParser.parse("https://host.example/abc"))
        XCTAssertEqual(result.secret.stableLink, "https://host.example/abc")
        XCTAssertNil(transport.requests.first { $0.url.path.hasSuffix("unrestrict/check") }?.headers["Authorization"])

        let (unsupported, _) = self.resolver(token: true) { request in
            request.url.host == "api.real-debrid.com" ? json(#"{"supported":0}"#) : HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>".utf8))
        }
        await expect(.notMedia) { _ = try await unsupported.resolve(LinkParser.parse("https://host.example/abc")) }
    }

    func testRegenerationFallsBackToFilesInTheAccount() async throws {
        let info = #"{"id":"T","filename":"Pack","hash":"\#(infoHash)","status":"downloaded","files":[{"id":1,"path":"/a/S01E01.mkv","bytes":10,"selected":1},{"id":2,"path":"/a/S01E02.mkv","bytes":20,"selected":1}],"links":["https://real-debrid.com/d/ONE","https://real-debrid.com/d/TWO"]}"#
        let (resolver, transport) = resolver(token: true) { [infoHash] request in
            let path = request.url.path
            if request.url.host == "addon.example" { return HTTPResponse(status: 404) }
            if path.hasSuffix("/downloads") { return HTTPResponse(status: 204) }
            if path.hasSuffix("/torrents") { return json(#"[{"id":"T","filename":"Pack","hash":"\#(infoHash.uppercased())","status":"downloaded","links":[]}]"#) }
            if path.hasSuffix("/torrents/info/T") { return json(info) }
            if path.hasSuffix("/unrestrict/link") { return json(#"{"id":"1","filename":"S01E02.mkv","filesize":20,"link":"https://real-debrid.com/d/TWO","download":"https://1.download.real-debrid.com/d/N/S01E02.mkv"}"#) }
            return mediaResponse(total: 20)
        }
        let old = SourceSecret(url: "https://addon.example/resolve/realdebrid/KEY/\(infoHash)/null/1/S01E02.mkv", resolver: ResolverInfo(service: "realdebrid", infoHash: infoHash, fileIndex: 1, filename: "S01E02.mkv"), filename: "S01E02.mkv", size: 20)
        let result = try await resolver.resolve(old)
        XCTAssertEqual(result.secret.stableLink, "https://real-debrid.com/d/TWO")
        XCTAssertEqual(transport.requests.last { $0.url.path.hasSuffix("unrestrict/link") }.map { String(decoding: $0.body!, as: UTF8.self) }, "link=https%3A%2F%2Freal-debrid.com%2Fd%2FTWO")
    }

    func testMultipleFilesAskInsteadOfGuessing() throws {
        let torrent = RealDebridTorrent(id: "T", filename: "Pack", hash: infoHash, status: "downloaded", links: ["l1", "l2"],
                                        files: [.init(id: 1, path: "/A.mkv", bytes: 1, selected: 1), .init(id: 2, path: "/B.mkv", bytes: 2, selected: 1), .init(id: 3, path: "/n.nfo", bytes: 1, selected: 0)])
        XCTAssertThrowsError(try SourceResolver.choose(from: torrent, secret: SourceSecret(url: "x"))) { error in
            guard case ResolveError.needsChoice(let choices) = error else { return XCTFail() }
            XCTAssertEqual(choices.map(\.name), ["A.mkv", "B.mkv"])
        }
        XCTAssertEqual(try SourceResolver.choose(from: torrent, secret: SourceSecret(url: "x", resolver: ResolverInfo(service: "realdebrid", fileIndex: 1))), "l2")
        XCTAssertEqual(try SourceResolver.choose(from: torrent, secret: SourceSecret(url: "x", filename: "A.mkv")), "l1")
    }

    func testWrongEpisodeIsReported() async throws {
        let (resolver, _) = resolver { _ in mediaResponse(name: "Show.S01E05.mkv") }
        let result = try await resolver.resolve(LinkParser.parse("https://addon.example/resolve/realdebrid/KEY/\(infoHash)/null/0/Show.S01E04.mkv"))
        XCTAssertEqual(result.file.mismatchedName, "Show.S01E04.mkv")
    }

    func testMissingAccountIsExplained() async {
        let (resolver, _) = resolver { _ in HTTPResponse(status: 404) }
        await expect(.accountMissing) { _ = try await resolver.resolve(SourceSecret(url: "https://1.download.real-debrid.com/d/OLD/Film.mkv", filename: "Film.mkv", size: 5)) }
    }

    func testServerWithoutRanges() async throws {
        let (resolver, _) = resolver { _ in HTTPResponse(status: 200, headers: ["Content-Length": "9000"], body: matroskaHead) }
        let file = try await resolver.resolve(LinkParser.parse("https://a.example/x.mkv")).file
        XCTAssertFalse(file.supportsRange)
        XCTAssertEqual(file.size, 9000)
    }

    func testContainersAndHeaders() {
        XCTAssertEqual(MediaContainer.detect(Data([0, 0, 0, 24] + Array("ftypisom".utf8) + [0, 0])), .mp4)
        XCTAssertEqual(MediaContainer.detect(Data([0, 0, 0, 24] + Array("ftypqt  ".utf8))), .quickTime)
        XCTAssertNil(MediaContainer.detect(Data("PK\u{3}\u{4}aaaaaaaaaaaaaaaa".utf8)))
        XCTAssertEqual(ContentRange("bytes 5-9/100")?.total, 100)
        XCTAssertNil(ContentRange("bytes */100"))
        XCTAssertEqual(SourceResolver.dispositionName("attachment; filename*=UTF-8''Citt%C3%A0.mkv"), "Città.mkv")
        XCTAssertEqual(SourceResolver.dispositionName("attachment; filename=\"../../etc/evil.mkv\""), "evil.mkv")
    }
}

final class MetadataTests: XCTestCase {
    func testTMDBTokenStaysInHeaderAndLinksAreNeverSent() async throws {
        let transport = MockTransport { request in
            request.url.path.contains("search") ? json(#"{"results":[{"id":7,"title":"Example Movie","original_title":"Example Movie","release_date":"2025-02-01","popularity":3,"poster_path":"/p.jpg"},{"id":8,"title":"Example Movies","release_date":"1990-02-01"}]}"#)
                : json(#"{"id":7,"title":"Film di Esempio","original_title":"Example Movie","release_date":"2025-02-01","overview":"Trama","genres":[{"id":1,"name":"Dramma"}],"runtime":101,"vote_average":7.26,"original_language":"en","poster_path":"/p.jpg","backdrop_path":"/b.jpg","credits":{"cast":[{"name":"A","character":"B"}]},"imdb_id":"tt0000007"}"#)
        }
        let token = String(repeating: "k", count: 60)
        let title = await MetadataService(tmdbKey: token, language: "it-IT", transport: transport).identify(ReleaseName.parse("Example.Movie.2025.2160p.mkv"))
        XCTAssertEqual(title.title, "Film di Esempio")
        XCTAssertEqual(title.metadataState, .matched)
        XCTAssertEqual(title.rating, 7.3)
        XCTAssertEqual(title.backdropURL, "https://image.tmdb.org/t/p/w1280/b.jpg")
        for request in transport.requests {
            XCTAssertFalse(request.url.absoluteString.contains(token))
            XCTAssertFalse(request.url.absoluteString.contains(".mkv"))
        }
    }

    func testFallsBackToCinemetaAndSurvivesOutage() async {
        let transport = MockTransport { request in
            if request.url.host == "api.themoviedb.org" { return json("{}", status: 401) }
            return request.url.path.contains("catalog") ? json(#"{"metas":[{"id":"tt1","imdb_id":"tt1","type":"movie","name":"Example Movie","releaseInfo":"2025"}]}"#)
                : json(#"{"meta":{"name":"Example Movie","year":"2025","genre":["Drama"],"runtime":"102 min","imdbRating":"6.8","imdb_id":"tt1","moviedb_id":7,"cast":null,"poster":"https://p.example/x"}}"#)
        }
        let title = await MetadataService(tmdbKey: "bad", language: "it-IT", transport: transport).identify(ReleaseName.parse("Example.Movie.2025.mkv"))
        XCTAssertEqual(title.imdbID, "tt1")
        XCTAssertEqual(title.runtimeMinutes, 102)
        XCTAssertEqual(title.year, 2025)
        let offline = await MetadataService(tmdbKey: nil, language: "en-US", transport: MockTransport { _ in throw URLError(.notConnectedToInternet) }).identify(ReleaseName.parse("Example.Series.S01E02.mkv"))
        XCTAssertEqual(offline.title, "Example Series")
        XCTAssertEqual(offline.kind, .show)
        XCTAssertEqual(offline.metadataState, .missing)
    }

    func testMatchingPrefersTheRightYearAndFlagsDoubt() {
        func candidate(_ id: String, _ title: String, _ year: Int?, _ popularity: Double) -> MetadataCandidate { MetadataCandidate(provider: .tmdb, remoteID: id, kind: .movie, title: title, year: year, popularity: popularity) }
        let remakes = [candidate("1", "Dune", 1984, 10), candidate("2", "Dune", 2021, 90)]
        XCTAssertEqual(MetadataMatcher.best(remakes, title: "Dune", year: 1984)?.candidate.remoteID, "1")
        XCTAssertEqual(MetadataMatcher.best(remakes, title: "Dune", year: 2021)?.confident, true)
        XCTAssertNil(MetadataMatcher.best([candidate("3", "Completely Different", 2000, 1)], title: "Dune", year: 2021))
        XCTAssertNil(MetadataMatcher.best([candidate("4", "Dune World", 1999, 1)], title: "Dune", year: nil))
        XCTAssertNil(MetadataMatcher.best([candidate("5", "The Big Bunny", 2014, 1)], title: "Big Buck Bunny", year: 2008))
        XCTAssertEqual(MetadataMatcher.best([candidate("6", "Dune", 1999, 1)], title: "Dune", year: 2021)?.confident, false)
    }
}
