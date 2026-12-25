import XCTest
@testable import ReelCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Real transfers through URLSession against Scripts/test_server.py.
final class DownloadTests: XCTestCase {
    private var folder: URL!
    private var server: TestServer!
    private var store: LibraryStore!
    private var secrets: MemorySecretStore!
    private var paths: ReelPaths!
    private var coordinator: DownloadCoordinator!
    private let free = Locked<Int64>(1 << 40)

    final class Locked<T>: @unchecked Sendable {
        private let lock = NSLock(); private var stored: T
        init(_ value: T) { stored = value }
        var value: T { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }

    override func setUpWithError() throws {
        folder = temporaryFolder()
        server = try TestServer()
        secrets = MemorySecretStore()
        try open()
    }
    override func tearDown() { coordinator = nil; store = nil; server.stop(); try? FileManager.default.removeItem(at: folder) }

    /// Also used to simulate an app restart: everything in memory is new.
    private func open(segment: Int64 = 1 << 20, settings: DownloadSettings = DownloadSettings()) throws {
        paths = try ReelPaths(media: folder.appendingPathComponent("media"), support: folder.appendingPathComponent("support"))
        store = try LibraryStore(path: paths.database.path)
        let transport = URLSessionTransport()
        let client = RealDebridClient(token: "SYNTHETIC-TOKEN", transport: transport, base: URL(string: server.base + "/rest/1.0/")!, limiter: RateLimiter(limit: 1000), retryDelay: 0)
        let resolver = SourceResolver(transport: transport, realDebrid: client, policy: LinkPolicy(allowLoopback: true))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 4
        coordinator = DownloadCoordinator(store: store, secrets: secrets, paths: paths, backend: URLSessionTransferBackend(configuration: configuration, staging: paths.staging),
                                          settings: settings, segmentSize: segment, retryUnit: 0.05, freeSpace: { [free] in free.value },
                                          resolve: { try await resolver.resolve($0) }, readRange: { try await resolver.read($0, range: $1) })
    }

    private func add(_ path: String, name: String = "Example.Movie.2025.mkv") throws -> String {
        let link = try LinkParser.parse(server.base + path)
        var secret = SourceSecret(url: link.url.absoluteString)
        if case .resolver(let info) = link.kind { secret.resolver = info }
        let result = try store.importMedia(ImportDraft(title: MediaTitle(kind: .movie, title: name, year: 2025), filename: name, size: nil, sourceKind: .direct, host: "test", identity: secret.identity))
        try secrets.set(secret, forSource: result.sourceID)
        return result.versionID
    }

    private func finished(_ version: String) throws -> LocalFile? { try store.file(versionID: version) }
    private func state(_ version: String) throws -> DownloadState? { try store.download(versionID: version)?.state }
    private func issue(_ version: String) throws -> DownloadIssue? { try store.download(versionID: version)?.issue }

    private func sha256(_ url: URL) throws -> String {
        let process = Process(); let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", "import hashlib,sys;h=hashlib.sha256();f=open(sys.argv[1],'rb')\nfor b in iter(lambda:f.read(1<<20),b''):h.update(b)\nprint(h.hexdigest())", url.path]
        process.standardOutput = pipe
        try process.run()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func assertIntact(_ version: String, size: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        let local = try XCTUnwrap(finished(version), file: file, line: line)
        XCTAssertEqual(local.size, Int64(size), file: file, line: line)
        let expected = try JSONSerialization.jsonObject(with: await server.get("/sha?size=\(size)")) as? [String: String]
        XCTAssertEqual(try sha256(paths.url(for: local)), expected?["sha256"], "content differs", file: file, line: line)
        XCTAssertEqual(try store.snapshot().items.first?.isDownloaded, true, file: file, line: line)
        XCTAssertNil(try store.download(versionID: version), file: file, line: line)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: paths.partial.path) + FileManager.default.contentsOfDirectory(atPath: paths.staging.path)
        XCTAssertEqual(leftovers, [], file: file, line: line)
        XCTAssertFalse(secrets.keys.contains { $0.hasPrefix("resolved.") }, file: file, line: line)
    }

    func testCompleteDownload() async throws {
        let size = 10_500_123
        let version = try add("/file/virtual-\(size).mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: size)
    }

    private func waitUntil(_ timeout: TimeInterval = 20, message: String, line: UInt = #line, _ condition: () async throws -> Bool) async throws {
        try await ReelCoreTests.waitUntil(timeout, message, line: line, condition)
    }

    func testResolverLinkThroughRedirect() async throws {
        let version = try add("/resolve/realdebrid/KEY/\(String(repeating: "a", count: 40))/null/0/virtual-3000000.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: 3_000_000)
        for request in try await server.requests() where !(request["path"] as? String ?? "").hasPrefix("/rest") { XCTAssertTrue(request["auth"] is NSNull) }
    }

    func testServerWithoutRangeSupport() async throws {
        let version = try add("/norange/virtual-5000000.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: 5_000_000)
    }

    func testInterruptedConnectionsRecover() async throws {
        try await server.control("failures=6&fail_after=300000")
        let version = try add("/file/virtual-8000000.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: 8_000_000)
    }

    func testPauseAndResumeKeepsProgress() async throws {
        try await server.control("delay=0.06")
        let size = 24_000_000
        let version = try add("/file/virtual-\(size).mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "some ranges") { (try store.download(versionID: version)?.plan?.completed.count ?? 0) >= 3 }
        await coordinator.pause(version)
        XCTAssertEqual(try state(version), .paused)
        try await Task.sleep(nanoseconds: 300_000_000)
        let kept = try XCTUnwrap(store.download(versionID: version)?.plan?.completed.count)
        try await server.control("clear=1&delay=0")
        await coordinator.resume(version)
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: size)
        let ranges = try await server.requests().filter { ($0["path"] as? String)?.hasPrefix("/file") == true && ($0["range"] as? String)?.hasSuffix("-4095") == false }
        XCTAssertLessThanOrEqual(ranges.count, 23 - kept + 2, "finished ranges were downloaded again")
    }

    func testExpiredLinkIsRenewedMidDownload() async throws {
        try await server.control("delay=0.08")
        let version = try add("/resolve/realdebrid/KEY/\(String(repeating: "b", count: 40))/null/0/virtual-12000000.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "some ranges") { (try store.download(versionID: version)?.plan?.completed.count ?? 0) >= 2 }
        try await server.control("expire=1&delay=0")
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: 12_000_000)
    }

    func testDeadSourceIsReportedAndCanBeReplaced() async throws {
        let version = try add("/resolve/realdebrid/KEY/\(String(repeating: "c", count: 40))/null/0/virtual-2000000.mkv")
        try await server.control("resolvable=false")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "failure") { try state(version) == .failed }
        XCTAssertEqual(try issue(version), .placeholder)
        let gone = try add("/file/unknown.mkv", name: "Gone.2020.mkv")
        await coordinator.enqueue(versionID: gone)
        try await waitUntil(message: "expiry") { try state(gone) == .sourceExpired }
        XCTAssertEqual(try store.source(versionID: gone)?.status, .expired)
        // Replacing the source makes the same entry downloadable again.
        let link = SourceSecret(url: server.base + "/file/virtual-2000000.mkv")
        let result = try store.importMedia(ImportDraft(title: MediaTitle(kind: .movie, title: "x"), filename: "New.mkv", size: nil, sourceKind: .direct, host: "h", identity: link.identity), mode: .replaceSource(versionID: gone))
        try secrets.set(link, forSource: result.sourceID)
        await coordinator.resume(gone)
        try await waitUntil(message: "download") { try finished(gone) != nil }
    }

    func testChangedFileIsNeverMixed() async throws {
        try await server.control("delay=0.15") // Slow enough that the pause comes before the end.
        let version = try add("/file/virtual-9000000.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "some ranges") { (try store.download(versionID: version)?.plan?.completed.count ?? 0) >= 2 }
        await coordinator.pause(version)
        try await server.control("salt=5&delay=0") // Same name and size, other content.
        await coordinator.resume(version)
        try await waitUntil(message: "detection") { try state(version) == .failed }
        XCTAssertEqual(try issue(version), .fileChanged)
        await coordinator.resume(version) // An explicit retry starts over with the new file.
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: 9_000_000)
    }

    /// A range of an abandoned attempt arrives after the download was started over.
    func testLateRangeFromAnOldAttemptIsIgnored() async throws {
        let backend = ManualBackend()
        let file = ResolvedFile(url: URL(string: "https://x.example/a.mkv")!, filename: "a.mkv", size: 2 << 20, container: .matroska, supportsRange: true, headHash: "h")
        let secret = SourceSecret(url: "https://x.example/a.mkv")
        coordinator = DownloadCoordinator(store: store, secrets: secrets, paths: paths, backend: backend, settings: DownloadSettings(), segmentSize: 1 << 20, retryUnit: 0, freeSpace: { 1 << 40 },
                                          resolve: { _ in (file, secret) }, readRange: { _, _ in Data() })
        let version = try add("/file/virtual-1.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        let old = try XCTUnwrap(backend.started.first?.key)
        backend.emit(.failed(old, .fileChanged))
        try await waitUntil(message: "failure") { try state(version) == .failed }
        await coordinator.resume(version)
        try await waitUntil(message: "second attempt") { backend.started.count == 4 }
        let staged = folder.appendingPathComponent("late.seg"); try Data(repeating: 9, count: 1 << 20).write(to: staged)
        backend.emit(.finished(old, staged))
        try await waitUntil(message: "cleanup") { !FileManager.default.fileExists(atPath: staged.path) }
        XCTAssertEqual(try store.download(versionID: version)?.plan?.completed, [])
    }

    func testErrorPagesAreNeverSaved() async throws {
        for path in ["/html/a.mkv", "/lying/b.mkv", "/json/c.mkv"] {
            let version = try add(path, name: path)
            await coordinator.start(); await coordinator.enqueue(versionID: version)
            try await waitUntil(message: "failure of \(path)") { try state(version) == .failed }
            XCTAssertEqual(try issue(version), .notMedia, path)
        }
        XCTAssertEqual(try store.files(), [])
    }

    func testNotEnoughSpace() async throws {
        free.value = 1_000_000
        let version = try add("/file/virtual-9000000.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "failure") { try state(version) == .failed }
        XCTAssertEqual(try issue(version), .noSpace)
        free.value = 1 << 40
        await coordinator.resume(version)
        try await waitUntil(message: "download") { try finished(version) != nil }
    }

    func testRestartContinuesWhereItStopped() async throws {
        try await server.control("delay=0.06")
        let size = 16_000_000
        let version = try add("/file/virtual-\(size).mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "some ranges") { (try store.download(versionID: version)?.plan?.completed.count ?? 0) >= 4 }
        let id = try XCTUnwrap(store.download(versionID: version)?.id)
        // The process dies: nothing is saved on the way out.
        coordinator = nil; store = nil
        try await server.control("clear=1&delay=0")
        try open()
        // A range that had arrived but was not merged yet.
        let plan = try XCTUnwrap(store.download(id)?.plan); let segment = try XCTUnwrap(plan.missing.last); let range = plan.range(of: segment)
        let staged = URLSessionTransferBackend.stagedURL(TransferKey(downloadID: id, segment: segment, generation: plan.generation), in: paths.staging)
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        var request = HTTPRequest(URL(string: server.base + "/file/virtual-\(size).mkv")!); request.headers["Range"] = "bytes=\(range.lowerBound)-\(range.upperBound - 1)"
        try await URLSessionTransport().send(request).body.write(to: staged)
        await coordinator.start()
        try await waitUntil(message: "download") { try finished(version) != nil }
        try await assertIntact(version, size: size)
    }

    func testCancelRemovesEverythingButTheEntry() async throws {
        try await server.control("delay=0.02")
        let version = try add("/file/virtual-20000000.mkv")
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(message: "progress") { (try store.download(versionID: version)?.plan?.completed.count ?? 0) >= 1 }
        await coordinator.cancel(version)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(try store.download(versionID: version))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.partial.path), [])
        XCTAssertEqual(try store.snapshot().items.count, 1)
    }

    func testQueueRespectsLimit() async throws {
        var settings = DownloadSettings(); settings.simultaneous = 1
        try open(settings: settings)
        try await server.control("delay=0.01")
        let versions = try (0..<3).map { try add("/file/virtual-300000\($0).mkv", name: "Film \($0).mkv") }
        await coordinator.start()
        for version in versions { await coordinator.enqueue(versionID: version) }
        var peak = 0
        try await waitUntil(message: "all downloads") {
            peak = max(peak, try store.downloads().filter(\.state.isActive).count)
            return try store.files().count == 3
        }
        XCTAssertEqual(peak, 1)
    }

    /// While one link takes long to resolve, other downloads must keep moving.
    func testSlowLinkDoesNotBlockOthers() async throws {
        let backend = ManualBackend()
        let file = ResolvedFile(url: URL(string: "https://x.example/a.mkv")!, filename: "a.mkv", size: Int64(matroskaHead.count), container: .matroska, supportsRange: true, headHash: "h")
        coordinator = DownloadCoordinator(store: store, secrets: secrets, paths: paths, backend: backend, settings: DownloadSettings(), segmentSize: 1 << 20, retryUnit: 0, freeSpace: { 1 << 40 },
                                          resolve: { secret in if secret.url.contains("slow") { try await Task.sleep(nanoseconds: 30_000_000_000) }; return (file, secret) }, readRange: { _, _ in Data() })
        let versions = try ["/file/a.mkv", "/file/b.mkv", "/file/slow.mkv"].map { try add($0, name: $0) }
        await coordinator.start()
        for version in versions { await coordinator.enqueue(versionID: version) }
        XCTAssertEqual(backend.started.count, 2)
        for (index, request) in backend.started.enumerated() {
            let staged = folder.appendingPathComponent("\(index).seg"); try matroskaHead.write(to: staged)
            backend.emit(.finished(request.key, staged))
        }
        try await waitUntil(5, message: "both quick downloads") { try store.files().count == 2 }
        XCTAssertEqual(try state(versions[2]), .resolving)
    }

    /// 700 MB, checked for constant memory use and correct content.
    func testLargeFileUsesLittleMemory() async throws {
        try open(segment: 64 << 20)
        let size = 700 << 20
        let version = try add("/file/virtual-\(size).mkv")
        let before = Self.residentMegabytes()
        var peak = before
        await coordinator.start(); await coordinator.enqueue(versionID: version)
        try await waitUntil(50, message: "download") { peak = max(peak, Self.residentMegabytes()); return try finished(version) != nil }
        XCTAssertLessThan(peak - before, 200, "memory grew from \(before) to \(peak) MB")
        XCTAssertEqual(try finished(version)?.size, Int64(size))
        XCTAssertEqual(Reconciler.check(paths.url(for: try XCTUnwrap(finished(version))), expectedSize: Int64(size)), .good)
    }

    private static func residentMegabytes() -> Int {
        guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8), let line = status.split(separator: "\n").first(where: { $0.hasPrefix("VmRSS") }) else { return 0 }
        return (Int(line.split(separator: " ").dropFirst().first ?? "0") ?? 0) / 1024
    }

    func testPlanMath() {
        func plan(_ total: Int64) -> DownloadPlan { DownloadPlan(file: ResolvedFile(url: URL(string: "https://x.example")!, filename: "x.mkv", size: total, container: .matroska, supportsRange: true, headHash: "")) }
        for total in [1, 32 << 20, (32 << 20) + 1, 2 << 30, 50 << 30, 120 << 30] as [Int64] {
            let plan = plan(total)
            var covered: Int64 = 0
            for segment in 0..<plan.segmentCount { XCTAssertEqual(plan.range(of: segment).lowerBound, covered); covered = plan.range(of: segment).upperBound }
            XCTAssertEqual(covered, total)
        }
        XCTAssertLessThanOrEqual(plan(50 << 30).segmentCount, 200)
    }
}
