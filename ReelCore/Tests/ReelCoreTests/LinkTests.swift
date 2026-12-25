import XCTest
@testable import ReelCore

final class LinkTests: XCTestCase {
    private let infoHash = String(repeating: "ab12", count: 10)
    private let key = "SYNTHETICKEY0000000000000000000000000000000000000000"

    func testResolverLinkFromStremio() throws {
        let link = try LinkParser.parse("https://torrentio.strem.fun/resolve/realdebrid/\(key)/\(infoHash)/null/3/Example.Series.S02E04.MULTi.1080p.WEB.H265.mkv")
        guard case .resolver(let info) = link.kind else { return XCTFail("\(link.kind)") }
        XCTAssertEqual(info, ResolverInfo(service: "realdebrid", infoHash: infoHash, fileIndex: 3, filename: "Example.Series.S02E04.MULTi.1080p.WEB.H265.mkv"))
        XCTAssertFalse("\(info)".contains(key))
    }

    func testResolverWithoutIndexOrName() throws {
        let link = try LinkParser.parse("https://torrentio.strem.fun/resolve/realdebrid/\(key)/\(infoHash)/null/undefined")
        guard case .resolver(let info) = link.kind else { return XCTFail() }
        XCTAssertEqual(info.infoHash, infoHash)
        XCTAssertNil(info.fileIndex)
    }

    func testRealDebridLinks() throws {
        XCTAssertEqual(try LinkParser.parse("https://sgp1-4.download.real-debrid.com/d/ABCDEF123/Example.Movie.2025.mkv").kind, .realDebridDownload)
        XCTAssertEqual(try LinkParser.parse("https://real-debrid.com/d/ABCDEF123").kind, .realDebridLink)
        // A look-alike host must not be mistaken for the real service.
        XCTAssertEqual(try LinkParser.parse("https://real-debrid.com.evil.example/d/x").kind, .unknown)
    }

    func testDirectAndPlainText() throws {
        let link = try LinkParser.parse("Guarda questo: https://cdn.example.com/video/Example.Movie.2025.2160p.WEB-DL.H265.mkv, bello!")
        XCTAssertEqual(link.kind, .directFile)
        XCTAssertEqual(link.url.absoluteString, "https://cdn.example.com/video/Example.Movie.2025.2160p.WEB-DL.H265.mkv")
        XCTAssertEqual(try LinkParser.parse("https://cdn.example.com/get?id=4&filename=Film.mkv").suggestedName, "Film.mkv")
    }

    func testExternalPlayerHandoffs() throws {
        let inner = "https://cdn.example.com/a/Film.mkv?sig=a%2Bb"
        let encoded = inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        for wrapped in ["open-vidhub://x-callback-url/open?on-success=stremio%3A%2F%2F&url=\(encoded)", "reel://import?url=\(encoded)", "infuse://x-callback-url/play?url=\(encoded)",
                        "vlc-x-callback://x-callback-url/stream?url=\(encoded)", "outplayer://cdn.example.com/a/Film.mkv?sig=a%2Bb"] {
            XCTAssertEqual(try LinkParser.parse(wrapped).url.absoluteString, inner, wrapped)
        }
    }

    func testThingsThatAreNotVideos() throws {
        XCTAssertEqual(try LinkParser.parse("magnet:?xt=urn:btih:\(infoHash)&dn=x").kind, .magnet)
        XCTAssertEqual(try LinkParser.parse("http://127.0.0.1:11470/\(infoHash)/0").kind, .stremioLocalServer)
        XCTAssertEqual(try LinkParser.parse("https://example.com/live/master.m3u8").kind, .playlist)
        guard case .stremioPage(let page) = try LinkParser.parse("https://web.stremio.com/#/detail/series/tt0944947/tt0944947%3A2%3A4").kind else { return XCTFail() }
        XCTAssertEqual(page, StremioReference(type: "series", imdbID: "tt0944947", season: 2, episode: 4))
        XCTAssertThrowsError(try LinkParser.parse("just some words")) { XCTAssertEqual($0 as? LinkError, .noLinkFound) }
        XCTAssertThrowsError(try LinkParser.parse(""))
    }

    func testStreamPreferredOverPage() throws {
        XCTAssertEqual(try LinkParser.parse("https://www.stremio.com/x https://cdn.example.com/Film.mp4").kind, .directFile)
    }

    func testPolicyBlocksUnsafeAddresses() throws {
        let policy = LinkPolicy.standard
        for bad in ["https://192.168.1.10/a.mkv", "https://10.0.0.1/a.mkv", "https://127.0.0.1/a.mkv", "https://localhost/a", "https://raspberrypi.local/a", "https://169.254.169.254/x", "https://172.20.0.1/x",
                    "https://100.100.1.1/x", "https://[::1]/a", "https://[fd00::1]/a", "https://[::ffff:10.0.0.1]/a", "https://2130706433/a", "https://0x7f.0.0.1/a", "https://010.0.0.1/a", "https://router/a"] {
            XCTAssertThrowsError(try policy.validate(URL(string: bad)!), bad) { XCTAssertEqual($0 as? LinkError, .privateAddress, bad) }
        }
        XCTAssertThrowsError(try policy.validate(URL(string: "ftp://example.com/a.mkv")!))
        XCTAssertThrowsError(try policy.validate(URL(string: "file:///etc/passwd")!))
        XCTAssertThrowsError(try policy.validate(URL(string: "https://user:pass@example.com/a.mkv")!)) { XCTAssertEqual($0 as? LinkError, .containsCredentials) }
        XCTAssertEqual(try policy.validate(URL(string: "http://example.com/a.mkv")!).absoluteString, "https://example.com/a.mkv")
        XCTAssertNoThrow(try policy.validate(URL(string: "https://8.8.8.8/a.mkv")!))
    }

    func testRedaction() {
        let text = "GET https://torrentio.strem.fun/resolve/realdebrid/\(key)/\(infoHash)/null/0/Film.mkv Authorization: Bearer abc123 magnet:?xt=urn:btih:\(infoHash) token=xyz https://u:secretpass@h.example/x \(key)"
        let safe = Redactor.redact(text)
        for secret in [key, infoHash, "abc123", "xyz", "secretpass", "Film.mkv"] { XCTAssertFalse(safe.contains(secret), "\(secret) leaked in \(safe)") }
        XCTAssertTrue(safe.contains("torrentio.strem.fun"))
    }
}

final class ReleaseNameTests: XCTestCase {
    private func check(_ name: String, _ title: String, year: Int? = nil, season: Int? = nil, episode: Int? = nil, last: Int? = nil, resolution: String? = nil, codec: String? = nil,
                       languages: [String]? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let result = ReleaseName.parse(name)
        XCTAssertEqual(result.title, title, file: file, line: line)
        XCTAssertEqual(result.year, year, "year of \(name)", file: file, line: line)
        XCTAssertEqual(result.season, season, "season of \(name)", file: file, line: line)
        XCTAssertEqual(result.episode, episode, "episode of \(name)", file: file, line: line)
        XCTAssertEqual(result.lastEpisode, last, "last episode of \(name)", file: file, line: line)
        if let resolution { XCTAssertEqual(result.resolution, resolution, file: file, line: line) }
        if let codec { XCTAssertEqual(result.videoCodec, codec, file: file, line: line) }
        if let languages { XCTAssertEqual(result.languages, languages, "languages of \(name)", file: file, line: line) }
    }

    func testMovies() {
        check("Example.Movie.2025.2160p.WEB-DL.H265.mkv", "Example Movie", year: 2025, resolution: "2160p", codec: "HEVC")
        check("Blade.Runner.2049.2017.1080p.BluRay.x264-GROUP.mkv", "Blade Runner 2049", year: 2017, resolution: "1080p", codec: "H.264")
        check("1917.2019.ITA.ENG.1080p.BluRay.x265.mkv", "1917", year: 2019, codec: "HEVC", languages: ["it", "en"])
        check("2012.2009.720p.mkv", "2012", year: 2009, resolution: "720p")
        check("2001 A Space Odyssey (1968) [2160p] [4K] [BluRay] [5.1].mkv", "2001 A Space Odyssey", year: 1968, resolution: "2160p")
        check("La.vita.e.bella.1997.iTALiAN.AC3.BDRip.1080p.x264-Gruppo.mkv", "La vita e bella", year: 1997, resolution: "1080p", languages: ["it"])
        check("[ www.Site.com ] - The.Example.2020.HDRip.XviD.avi", "The Example", year: 2020)
        check("Movie Name With Spaces 2021 MULTi 2160p UHD BluRay REMUX HDR10 TrueHD 7.1 Atmos.mkv", "Movie Name With Spaces", year: 2021, resolution: "2160p", languages: ["multi"])
        check("Untitled.Film.mkv", "Untitled Film")
        check("Se7en.1995.REMASTERED.1080p.mkv", "Se7en", year: 1995)
    }

    func testEpisodes() {
        check("Example.Series.S02E04.MULTi.1080p.WEB.H265.mkv", "Example Series", season: 2, episode: 4, resolution: "1080p", codec: "HEVC", languages: ["multi"])
        check("Example Series 1x05 Titolo ITA.mkv", "Example Series", season: 1, episode: 5, languages: ["it"])
        check("Example.Series.S01E01E02.720p.HDTV.x264.mkv", "Example Series", season: 1, episode: 1, last: 2)
        check("Example.Series.S01E09-E10.1080p.mkv", "Example Series", season: 1, episode: 9, last: 10)
        check("Example.Series.S01E01.1080p.mkv", "Example Series", season: 1, episode: 1, resolution: "1080p")
        check("Example.Series.S01E03.720p.mkv", "Example Series", season: 1, episode: 3)
        check("The.Office.US.2005.S03E12.mkv", "The Office US", year: 2005, season: 3, episode: 12)
        check("[SubGroup] Example Anime - 07 [1080p][HEVC].mkv", "Example Anime", season: 1, episode: 7, resolution: "1080p", codec: "HEVC")
        check("Stagione 2 Episodio 3 - Prova.mkv", "Stagione 2 Episodio 3 - Prova", season: 2, episode: 3)
        check("Example.Series.S03.COMPLETE.1080p", "Example Series", season: 3, resolution: "1080p")
        check("Folder/Sub/Example.Series.s10e100.mp4", "Example Series", season: 10, episode: 100)
    }

    func testTechnicalDetails() {
        let release = ReleaseName.parse("Film.2024.2160p.WEB-DL.DV.HDR10.DDP5.1.Atmos.H.265-FLUX.mkv")
        XCTAssertEqual(release.hdr, "Dolby Vision")
        XCTAssertEqual(release.audio, "Dolby Atmos 5.1")
        XCTAssertEqual(release.source, "WEB-DL")
        XCTAssertEqual(release.group, "FLUX")
        XCTAssertEqual(ReleaseName.parse("Film.2024.1080p.AC3.5.1.mkv").audio, "AC-3 5.1")
        XCTAssertEqual(ReleaseName.parse("Film.2024.1080p.E-AC3.mkv").audio, "E-AC-3")
    }

    func testOddInputNeverCrashes() {
        for name in ["", ".", ".mkv", "/", "   ", "((((", "S01E01.mkv", "1080p.mkv", "2020.mkv", "🎬.2020.mkv", String(repeating: "a.", count: 500)] { _ = ReleaseName.parse(name) }
        XCTAssertEqual(ReleaseName.parse("S01E01.mkv").episode, 1)
    }

    func testNormalization() {
        XCTAssertEqual(TitleNormalizer.key("Amélie & the Città!"), "amelie and the citta")
        XCTAssertEqual(TitleNormalizer.sortKey("The Matrix"), "matrix")
        XCTAssertEqual(TitleNormalizer.sortKey("La La Land"), "la land")
        XCTAssertEqual(TitleNormalizer.sortKey("A"), "a")
    }
}
