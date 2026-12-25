import XCTest

/// Drives the real app in a simulator against Scripts/test_server.py on port 8123.
final class ReelUITests: XCTestCase {
    private let server = "http://127.0.0.1:8123"
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        try await control("offline=false&delay=0&resolvable=true&salt=0")
        await MainActor.run { app = XCUIApplication(); configure(run: UUID().uuidString) }
    }

    @MainActor private func configure(run: String) {
        app.launchEnvironment = ["REEL_TEST_SERVER": server, "REEL_TEST_RUN": run]
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    }

    private func control(_ query: String) async throws { _ = try await URLSession.shared.data(from: URL(string: "\(server)/control?\(query)")!) }

    @MainActor private func share(_ path: String) {
        let text = "\(server)\(path)".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        app.open(URL(string: "reel://import?text=\(text)")!)
    }

    @MainActor private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    @MainActor @discardableResult
    private func wait(_ element: XCUIElement, _ timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "missing: \(element)", file: file, line: line)
        return element
    }

    @MainActor private func addAndDownload(_ path: String) {
        share(path)
        let button = wait(element("downloadNow"))
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 10))
    }

    @MainActor private func openTitle(_ name: String, in section: String) {
        wait(app.staticTexts[section].firstMatch).tap()
        wait(element("poster-\(name)")).tap()
    }

    /// Share, import, resolve, download, play without any server, delete, keep the entry.
    @MainActor func testCompleteWorkflow() async throws {
        app.launch()
        snap("01 Empty library")
        share("/resolve/realdebrid/SYNTHETICKEY/\(String(repeating: "a", count: 40))/null/0/Big.Buck.Bunny.2008.1080p.MULTi.AC3.H265.mkv")
        XCTAssertEqual(wait(element("importTitle")).label, "Big Buck Bunny")
        let download = element("downloadNow")
        XCTAssertTrue(download.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        try await Task.sleep(for: .seconds(2))
        snap("02 Import")
        download.tap()
        XCTAssertTrue(download.waitForNonExistence(timeout: 10))
        openTitle("Big Buck Bunny", in: "Movies")
        let play = wait(element("play"), 40)
        snap("03 Downloaded")

        try await control("offline=true") // From here on nothing can be fetched.
        play.tap()
        try await playsForAWhile("04 Playing MKV offline")
        wait(element("titleMenu")).tap()
        wait(app.buttons["Remove Download"].firstMatch).tap()
        wait(element("download"))
        snap("05 Removed, still in library")
    }

    @MainActor private func playsForAWhile(_ name: String) async throws {
        wait(element("surface"))
        try await Task.sleep(for: .seconds(6))
        if !element("elapsed").exists { element("surface").tap() }
        let elapsed = wait(element("elapsed")).label
        snap(name)
        XCTAssertGreaterThan(seconds(elapsed), 2, "playback did not advance: \(elapsed)")
        if !element("closePlayer").exists { element("surface").tap() }
        wait(element("closePlayer")).tap()
        XCTAssertTrue(element("closePlayer").waitForNonExistence(timeout: 10))
    }

    private func seconds(_ clock: String) -> Int { clock.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } }

    @MainActor func testMP4PlaysOffline() async throws {
        app.launch()
        addAndDownload("/file/Sintel.2010.1080p.WEB.H264.AAC.mp4")
        openTitle("Sintel", in: "Movies")
        let play = wait(element("play"), 40)
        try await control("offline=true")
        play.tap()
        try await playsForAWhile("MP4 with AVFoundation")
    }

    /// The process is killed in the middle of a download and started again.
    @MainActor func testDownloadSurvivesTermination() async throws {
        app.launch()
        try await control("delay=0.2")
        addAndDownload("/file/virtual-90000000-Long.Film.2020.mkv")
        try await Task.sleep(for: .seconds(4))
        app.terminate()
        try await control("delay=0")
        app.launch()
        openTitle("virtual-90000000-Long Film", in: "Movies")
        wait(element("play"), 60)
    }

    @MainActor func testSeriesTokenAndSections() async throws {
        app.launch()
        for episode in ["04", "05"] { addAndDownload("/file/Example.Series.S02E\(episode).MULTi.1080p.WEB.H264.mkv") }
        share("/file/Big.Buck.Bunny.2008.1080p.MULTi.AC3.H265.mkv")
        let later = wait(element("addToLibrary"))
        XCTAssertTrue(later.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        later.tap()
        XCTAssertTrue(later.waitForNonExistence(timeout: 10))
        addAndDownload("/file/Sintel.2010.1080p.WEB.H264.AAC.mp4")
        // The same link again must be recognised.
        share("/file/Sintel.2010.1080p.WEB.H264.AAC.mp4")
        wait(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Already in your library'")).firstMatch)
        app.buttons["Cancel"].firstMatch.tap()
        try await Task.sleep(for: .seconds(2))
        snap("06 Home")
        app.staticTexts["TV Series"].firstMatch.tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'poster-'")).count, 1, "episodes must be grouped by show")
        wait(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'poster-'")).firstMatch).tap()
        try await Task.sleep(for: .seconds(1))
        snap("07 Series")
        app.staticTexts["Downloads"].firstMatch.tap()
        try await Task.sleep(for: .seconds(1))
        snap("08 Downloads")
        app.staticTexts["Settings"].firstMatch.tap()
        snap("09 Settings")
        wait(element("realDebrid")).tap()
        let field = wait(app.secureTextFields.firstMatch)
        field.tap(); field.typeText("WRONG"); wait(element("connect")).tap()
        wait(app.staticTexts["Real-Debrid did not accept this token."])
        field.tap(); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "SYNTHETIC-TOKEN"); element("connect").tap()
        wait(app.staticTexts["synthetic"])
        snap("10 Real-Debrid connected")
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        try await Task.sleep(for: .seconds(2))
        snap("11 Home portrait")
    }

    @MainActor func testUnusableLinksAreExplained() async throws {
        app.launch()
        for (link, message) in [("stremio:///detail/movie/tt1254207/tt1254207", "This is a title page, not a video"), ("magnet:?xt=urn:btih:\(String(repeating: "a", count: 40))", "Torrent links are not supported"), ("hello", "No video link found")] {
            app.open(URL(string: "reel://import?text=\(link.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)")!)
            wait(app.staticTexts[message])
            element("closeImport").tap()
            XCTAssertTrue(app.staticTexts[message].waitForNonExistence(timeout: 10))
        }
        share("/html/Film.2020.mkv")
        wait(app.staticTexts["This link is not a video"])
        element("closeImport").tap()
        try await control("resolvable=false")
        share("/resolve/realdebrid/KEY/\(String(repeating: "b", count: 40))/null/0/Film.2020.1080p.mkv")
        wait(app.staticTexts["The source is not ready"])
        snap("12 Source not ready")
    }
}
