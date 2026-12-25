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
        open("\(server)\(path)")
    }

    /// Opens a link the way another app would. Works whether Reel is running or not.
    @MainActor private func open(_ text: String) {
        let url = URL(string: "reel://import?text=\(text.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)")!
        if app.state == .runningForeground { XCUIDevice.shared.system.open(url) } else { app.open(url) }
    }

    private struct Missing: Error, CustomStringConvertible { let description: String }

    @MainActor private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    @MainActor @discardableResult
    private func wait(_ element: XCUIElement, _ timeout: TimeInterval = 20, line: UInt = #line) throws -> XCUIElement {
        // Thrown rather than asserted: an async test would otherwise carry on after a failure.
        if !element.waitForExistence(timeout: timeout) { snap("FAILED line \(line)"); throw Missing(description: "line \(line): missing \(element)") }
        return element
    }

    @MainActor private func press(_ id: String, line: UInt = #line) throws {
        let button = try wait(element(id), line: line)
        guard button.wait(for: \.isEnabled, toEqual: true, timeout: 30) else { snap("FAILED line \(line)"); throw Missing(description: "line \(line): \(id) stays disabled") }
        button.tap()
        guard button.waitForNonExistence(timeout: 10) else { snap("FAILED line \(line)"); throw Missing(description: "line \(line): \(id) had no effect") }
    }

    @MainActor private func addAndDownload(_ path: String) throws { share(path); try press("downloadNow") }

    @MainActor private func start(landscape: Bool = true) {
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
    }

    @MainActor private func openTitle(_ name: String, in section: String) throws {
        try wait(app.staticTexts[section].firstMatch).tap()
        try wait(element("poster-\(name)")).tap()
    }

    /// Share, import, resolve, download, play without any server, delete, keep the entry.
    @MainActor func testCompleteWorkflow() async throws {
        start()
        snap("01 Empty library")
        share("/resolve/realdebrid/SYNTHETICKEY/\(String(repeating: "a", count: 40))/null/0/Big.Buck.Bunny.2008.1080p.MULTi.AC3.H265.mkv")
        XCTAssertEqual(try wait(element("importTitle")).label, "Big Buck Bunny")
        try await Task.sleep(for: .seconds(3))
        snap("02 Import")
        try press("downloadNow")
        try openTitle("Big Buck Bunny", in: "Movies")
        let play = try wait(element("play"), 40)
        snap("03 Downloaded")

        try await control("offline=true") // From here on nothing can be fetched.
        play.tap()
        try await playsForAWhile("04 Playing MKV offline")
        try wait(element("titleMenu")).tap()
        try wait(app.buttons["Remove Download"].firstMatch).tap()
        try wait(element("download"))
        snap("05 Removed, still in library")
    }

    @MainActor private func playsForAWhile(_ name: String) async throws {
        try wait(element("surface"))
        try await Task.sleep(for: .seconds(6))
        // Paused, the controls stay on screen, however slow the simulator is.
        if !element("playPause").exists { element("surface").tap() }
        try wait(element("playPause")).tap()
        let elapsed = try wait(element("elapsed")).label
        snap(name)
        XCTAssertGreaterThan(seconds(elapsed), 2, "playback did not advance: \(elapsed)")
        try press("closePlayer")
    }

    private func seconds(_ clock: String) -> Int { clock.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } }

    @MainActor func testMP4PlaysOffline() async throws {
        start()
        try addAndDownload("/file/Sintel.2010.1080p.WEB.H264.AAC.mp4")
        try openTitle("Sintel", in: "Movies")
        let play = try wait(element("play"), 40)
        try await control("offline=true")
        play.tap()
        try await playsForAWhile("MP4 with AVFoundation")
    }

    /// The process is killed in the middle of a download and started again.
    @MainActor func testDownloadSurvivesTermination() async throws {
        start()
        try await control("delay=0.2")
        try addAndDownload("/file/virtual-90000000-Long.Film.2020.mkv")
        try await Task.sleep(for: .seconds(4))
        app.terminate()
        try await control("delay=0")
        app.launch()
        try openTitle("virtual-90000000-Long Film", in: "Movies")
        try wait(element("play"), 60)
    }

    @MainActor func testSeriesTokenAndSections() async throws {
        start()
        for episode in ["04", "05"] { try addAndDownload("/file/Example.Series.S02E\(episode).MULTi.1080p.WEB.H264.mkv") }
        // Films in the public domain, so that the screenshots show real artwork.
        for film in ["Metropolis.1927.1080p.BluRay.x264", "Nosferatu.1922.2160p.WEB.H265", "Night.of.the.Living.Dead.1968.1080p", "Charade.1963.720p", "The.General.1926.1080p.ITA"] {
            share("/named/3000000/\(film).mkv")
            try press("addToLibrary")
        }
        try addAndDownload("/file/Sintel.2010.1080p.WEB.H264.AAC.mp4")
        // The same link again must be recognised.
        share("/file/Sintel.2010.1080p.WEB.H264.AAC.mp4")
        try wait(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Already in your library'")).firstMatch)
        app.buttons["Cancel"].firstMatch.tap()
        try await Task.sleep(for: .seconds(2))
        snap("06 Home")
        app.staticTexts["Movies"].firstMatch.tap()
        try await Task.sleep(for: .seconds(2))
        snap("06b Movies")
        try wait(element("poster-Metropolis")).tap()
        try await Task.sleep(for: .seconds(2))
        snap("06c Movie")
        app.staticTexts["TV Series"].firstMatch.tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'poster-'")).count, 1, "episodes must be grouped by show")
        try wait(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'poster-'")).firstMatch).tap()
        try await Task.sleep(for: .seconds(1))
        snap("07 Series")
        app.staticTexts["Downloads"].firstMatch.tap()
        try wait(app.navigationBars["Downloads"], 8)
        snap("08 Downloads")
        app.staticTexts["Settings"].firstMatch.tap()
        try wait(app.navigationBars["Settings"], 8)
        snap("09 Settings")
        try wait(element("realDebrid")).tap()
        let field = try wait(app.secureTextFields.firstMatch)
        field.tap(); field.typeText("WRONG"); try wait(element("connect")).tap()
        try wait(app.staticTexts["Real-Debrid did not accept this token."])
        field.tap(); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "SYNTHETIC-TOKEN"); element("connect").tap()
        try wait(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'synthetic'")).firstMatch)
        snap("10 Real-Debrid connected")
        start(landscape: false)
        try await Task.sleep(for: .seconds(2))
        snap("11 Home portrait")
    }

    /// The real share sheet, from another app into Reel.
    @MainActor func testShareSheetFromSafari() async throws {
        start()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(URL(string: "\(server)/html/Film.2020.mkv")!)
        try wait(safari.staticTexts["Please log in"], 40)
        let share = safari.buttons["ShareButton"].exists ? safari.buttons["ShareButton"] : safari.buttons["Share"].firstMatch
        try wait(share).tap()
        let entry = safari.descendants(matching: .any).matching(NSPredicate(format: "label == 'Add to Reel'")).firstMatch
        let found = entry.waitForExistence(timeout: 20)
        snap("13 Share sheet")
        guard found else { throw Missing(description: "Add to Reel is not in the share sheet") }
        entry.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "Reel was not opened")
        // The page is not a video, and Reel saying so proves that the link arrived.
        try wait(app.staticTexts["This link is not a video"])
        snap("14 Arrived from share sheet")
    }

    @MainActor func testUnusableLinksAreExplained() async throws {
        start()
        for (link, message) in [("stremio:///detail/movie/tt1254207/tt1254207", "This is a title page, not a video"), ("magnet:?xt=urn:btih:\(String(repeating: "a", count: 40))", "Torrent links are not supported"), ("hello", "No video link found")] {
            open(link)
            try wait(app.staticTexts[message])
            element("closeImport").tap()
            XCTAssertTrue(app.staticTexts[message].waitForNonExistence(timeout: 10))
        }
        share("/html/Film.2020.mkv")
        try wait(app.staticTexts["This link is not a video"])
        element("closeImport").tap()
        try await control("resolvable=false")
        share("/resolve/realdebrid/KEY/\(String(repeating: "b", count: 40))/null/0/Film.2020.1080p.mkv")
        try wait(app.staticTexts["The source is not ready"])
        snap("12 Source not ready")
    }
}
