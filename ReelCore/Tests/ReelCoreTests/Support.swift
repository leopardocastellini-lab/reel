import Foundation
import XCTest
@testable import ReelCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers requests from a closure and remembers them.
final class MockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [HTTPRequest] = []
    let answer: @Sendable (HTTPRequest) throws -> HTTPResponse
    init(_ answer: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) { self.answer = answer }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { log.append(request) }
        return try answer(request)
    }
    var requests: [HTTPRequest] { lock.withLock { log } }
}

func json(_ text: String, status: Int = 200) -> HTTPResponse { HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8)) }

let matroskaHead = Data([0x1A, 0x45, 0xDF, 0xA3] + [UInt8](repeating: 1, count: 60))

func mediaResponse(total: Int64 = 1000, head: Data = matroskaHead, name: String? = nil) -> HTTPResponse {
    var headers = ["Content-Range": "bytes 0-\(head.count - 1)/\(total)", "Content-Type": "application/octet-stream"]
    if let name { headers["Content-Disposition"] = "attachment; filename=\"\(name)\"" }
    return HTTPResponse(status: 206, headers: headers, body: head)
}

func temporaryFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("reel-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs Scripts/test_server.py for the duration of one test case.
final class TestServer: @unchecked Sendable {
    private let process = Process()
    let port: Int
    var base: String { "http://127.0.0.1:\(port)" }

    init() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Scripts/test_server.py").standardizedFileURL
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        guard let port = line.split(separator: " ").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else { throw URLError(.cannotConnectToHost) }
        self.port = port
    }

    deinit { process.terminate() }
    func stop() { process.terminate() }

    @discardableResult
    func get(_ path: String) async throws -> Data { try await URLSessionTransport().send(HTTPRequest(URL(string: base + path)!)).body }
    func control(_ query: String) async throws { try await get("/control?\(query)") }
    func requests() async throws -> [[String: Any]] { try JSONSerialization.jsonObject(with: await get("/requests")) as? [[String: Any]] ?? [] }
}

func waitUntil(_ timeout: TimeInterval = 20, _ message: String = "condition", file: StaticString = #filePath, line: UInt = #line, _ condition: () async throws -> Bool) async rethrows {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if try await condition() { return }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTFail("Timed out waiting for \(message)", file: file, line: line)
}

/// Lets a test decide what the network does and when.
final class ManualBackend: TransferBackend, @unchecked Sendable {
    let events: AsyncStream<TransferEvent>
    private let continuation: AsyncStream<TransferEvent>.Continuation
    private let lock = NSLock()
    private var log: [TransferRequest] = []
    init() { (events, continuation) = AsyncStream.makeStream(of: TransferEvent.self) }
    var started: [TransferRequest] { lock.withLock { log } }
    func start(_ requests: [TransferRequest]) { lock.withLock { log += requests } }
    func cancel(downloadID: String) async {}
    func active() async -> Set<TransferKey> { [] }
    func emit(_ event: TransferEvent) { continuation.yield(event) }
}
