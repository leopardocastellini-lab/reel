import Foundation

public struct DownloadSettings: Equatable, Sendable {
    public var simultaneous = 2
    public var wifiOnly = true
    /// Bytes that must stay free on the device.
    public var reserve: Int64 = 2 << 30
    public init() {}
}

public struct DownloadProgress: Equatable, Sendable {
    public var versionID: String
    public var received: Int64
    public var total: Int64
    public var bytesPerSecond: Double

    public var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
    public var secondsRemaining: Double? { bytesPerSecond > 1000 && total > received ? Double(total - received) / bytesPerSecond : nil }
}

public enum DownloadUpdate: Sendable {
    case progress(DownloadProgress)
    /// Something was written to the database.
    case changed
    case finished(versionID: String)
    case failed(versionID: String, DownloadIssue)
    /// All background events have been processed.
    case caughtUp
}

/// Owns the queue and every decision about downloads: what runs, when to retry,
/// when a link must be renewed, and when a file is really complete.
public actor DownloadCoordinator {
    public typealias Resolve = @Sendable (SourceSecret) async throws -> (file: ResolvedFile, secret: SourceSecret)
    public typealias ReadRange = @Sendable (URL, Range<Int64>) async throws -> Data

    private struct Live {
        var url: URL?
        var received: [Int: Int64] = [:]
        var attempts: [Int: Int] = [:]
        var renewals = 0
        var renewing = false
        var meter = SpeedMeter()
        var lastProgress: TimeInterval = 0
    }

    private let store: LibraryStore
    private let secrets: any SecretStore
    private let paths: ReelPaths
    private let backend: any TransferBackend
    private let resolve: Resolve
    private let readRange: ReadRange
    private let freeSpace: @Sendable () -> Int64
    private let segmentSize: Int64?
    private let retryUnit: TimeInterval
    private var settings: DownloadSettings
    private var live: [String: Live] = [:]
    private var inBackground = false
    private var listener: Task<Void, Never>?

    public nonisolated let updates: AsyncStream<DownloadUpdate>
    private let publisher: AsyncStream<DownloadUpdate>.Continuation

    public init(store: LibraryStore, secrets: any SecretStore, paths: ReelPaths, backend: any TransferBackend, settings: DownloadSettings,
                segmentSize: Int64? = nil, retryUnit: TimeInterval = 2, freeSpace: @escaping @Sendable () -> Int64,
                resolve: @escaping Resolve, readRange: @escaping ReadRange) {
        self.store = store
        self.secrets = secrets
        self.paths = paths
        self.backend = backend
        self.settings = settings
        self.segmentSize = segmentSize
        self.retryUnit = retryUnit
        self.freeSpace = freeSpace
        self.resolve = resolve
        self.readRange = readRange
        (updates, publisher) = AsyncStream.makeStream(of: DownloadUpdate.self)
    }

    // MARK: Starting up

    /// Picks up where the last run ended, whether it was suspended, killed or restarted.
    public func start(inBackground: Bool = false) async {
        guard listener == nil else { return }
        self.inBackground = inBackground
        // Read before listening, so work that finished in the meantime is not started twice.
        let running = await backend.active()
        for record in (try? store.downloads()) ?? [] where record.state.isActive {
            guard var plan = record.plan, let url = secrets.string(for: SecretKey.resolved(record.id)).flatMap(URL.init(string:)) else {
                try? set(record.id, .queued)
                continue
            }
            // Ranges that arrived but were not merged before the app stopped.
            for segment in plan.missing {
                let staged = URLSessionTransferBackend.stagedURL(TransferKey(downloadID: record.id, segment: segment, generation: plan.generation), in: paths.staging)
                if ReelPaths.size(of: staged) == Int64(plan.range(of: segment).count), (try? absorb(staged, segment, record.id, &plan)) != nil { continue }
            }
            live[record.id] = Live(url: url)
            try? set(record.id, .downloading)
            if plan.isComplete { finalize(record.id) } else { launch(record.id, plan, segments: plan.missing.filter { !running.contains(TransferKey(downloadID: record.id, segment: $0, generation: plan.generation)) }) }
        }
        listener = Task { [weak self, events = backend.events] in
            for await event in events { await self?.handle(event) }
        }
        await schedule()
    }

    public func apply(_ settings: DownloadSettings) async {
        let networkChanged = settings.wifiOnly != self.settings.wifiOnly
        self.settings = settings
        if networkChanged { // Running requests keep their old permission, so they are replaced.
            for id in live.keys where (try? store.download(id))?.state == .downloading {
                await backend.cancel(downloadID: id)
                if let plan = try? store.download(id)?.plan { live[id]?.received = [:]; launch(id, plan, segments: plan.missing) }
            }
        }
        await schedule()
    }

    /// Requests made in the foreground run at once; those made in the background may
    /// be postponed by iOS. So the waiting queue is handed over before leaving.
    public func enterBackground() async {
        inBackground = true
        for record in (try? store.downloads()) ?? [] where record.state == .queued { await begin(record.id) }
    }

    public func enterForeground() async {
        inBackground = false
        await schedule()
    }

    // MARK: Commands

    public func enqueue(versionID: String) async {
        guard (try? store.file(versionID: versionID)) == nil else { return }
        if let existing = try? store.download(versionID: versionID) { await resume(existing.versionID); return }
        try? store.save(DownloadRecord(versionID: versionID))
        publisher.yield(.changed)
        await schedule()
    }

    public func pause(_ versionID: String) async {
        guard let record = try? store.download(versionID: versionID), record.state != .paused else { return }
        try? set(record.id, .paused)
        live[record.id] = nil
        await backend.cancel(downloadID: record.id)
        await schedule()
    }

    /// Resumes a paused download and retries a failed one.
    public func resume(_ versionID: String) async {
        guard let record = try? store.download(versionID: versionID), !record.state.isActive, record.state != .queued else { return }
        if record.issue == .fileChanged || record.issue == .corrupted { discard(record.id, keepRecord: true) }
        try? set(record.id, .queued)
        await schedule()
    }

    public func cancel(_ versionID: String) async {
        guard let record = try? store.download(versionID: versionID) else { return }
        live[record.id] = nil
        await backend.cancel(downloadID: record.id)
        discard(record.id, keepRecord: false)
        publisher.yield(.changed)
        await schedule()
    }

    public func moveToFront(_ versionID: String) async {
        guard var record = try? store.download(versionID: versionID), let first = try? store.downloads().first else { return }
        record.position = first.position - 1
        try? store.save(record)
        publisher.yield(.changed)
    }

    public func pauseAll() async {
        for record in (try? store.downloads()) ?? [] where record.state == .queued { try? set(record.id, .paused) }
        for record in (try? store.downloads()) ?? [] where record.state.isActive { await pause(record.versionID) }
    }

    public func resumeAll() async {
        for record in (try? store.downloads()) ?? [] where record.state == .paused || record.state == .failed { try? set(record.id, .queued) }
        await schedule()
    }

    /// Tries again after temporary problems, for example when the network is back.
    public func retryTransientFailures() async {
        for record in (try? store.downloads()) ?? [] where record.state == .failed && record.issue?.isTransient == true { try? set(record.id, .queued) }
        await schedule()
    }

    private func discard(_ id: String, keepRecord: Bool) {
        try? FileManager.default.removeItem(at: paths.partialFile(id))
        try? FileManager.default.removeItem(at: paths.staging.appendingPathComponent(id))
        try? secrets.set(nil as Data?, for: SecretKey.resolved(id))
        if keepRecord, var record = try? store.download(id) { record.plan = nil; try? store.save(record) } else { try? store.removeDownload(id) }
    }

    // MARK: Queue

    private func schedule() async {
        while true {
            let records = (try? store.downloads()) ?? []
            guard records.filter(\.state.isActive).count < max(1, settings.simultaneous), let next = records.first(where: { $0.state == .queued }) else { return }
            await begin(next.id)
        }
    }

    private func set(_ id: String, _ state: DownloadState, issue: DownloadIssue? = nil) throws {
        guard var record = try store.download(id), record.state.canBecome(state) else { return }
        record.state = state
        record.issue = issue
        try store.save(record)
        publisher.yield(.changed)
    }

    private func fail(_ id: String, _ issue: DownloadIssue) async {
        guard let record = try? store.download(id), record.state.isActive else { return }
        try? set(id, issue == .sourceExpired ? .sourceExpired : .failed, issue: issue)
        if issue == .sourceExpired { try? store.setSourceStatus(.expired, versionID: record.versionID) }
        live[id] = nil
        await backend.cancel(downloadID: id)
        publisher.yield(.failed(versionID: record.versionID, issue))
        await inTurn { await self.schedule() }
    }

    /// Obtains a working link and starts, or continues, the transfer.
    private func begin(_ id: String) async {
        guard let record = try? store.download(id), record.state == .queued, let source = try? store.source(versionID: record.versionID) else { return }
        try? set(id, .resolving)
        live[id] = Live()
        guard let secret = secrets.source(source.id) else { await fail(id, .sourceExpired); return }
        do {
            let result = try await resolve(secret)
            // The user may have paused or cancelled while the link was being resolved.
            guard let current = try store.download(id), current.state == .resolving, live[id] != nil else { return }
            try secrets.set(result.secret, forSource: source.id)
            try store.setSourceStatus(.ok, versionID: record.versionID)
            var plan = current.plan ?? DownloadPlan(file: result.file, segmentSize: segmentSize)
            if current.plan != nil {
                guard try await matches(plan, result.file, id) else { await fail(id, .fileChanged); return }
                guard (try store.download(id))?.state == .resolving else { return }
                if !plan.supportsRange { plan = DownloadPlan(file: result.file, segmentSize: segmentSize) }
            }
            guard hasRoom(for: plan) else { await fail(id, .noSpace); return }
            if plan.supportsRange { try PartialFile.prepare(paths.partialFile(id), size: plan.total) }
            try secrets.set(result.file.url.absoluteString, for: SecretKey.resolved(id))
            var updated = current
            updated.plan = plan
            updated.state = .downloading
            updated.issue = nil
            try store.save(updated)
            if plan.total > 0 { try store.setVersionSize(plan.total, versionID: record.versionID) }
            live[id]?.url = result.file.url
            publisher.yield(.changed)
            launch(id, plan, segments: plan.missing)
        } catch let error as ResolveError { await fail(id, error.issue) } catch is CancellationError { try? set(id, .queued) } catch { await fail(id, Self.isDiskFull(error) ? .noSpace : .unknown) }
    }

    /// Getting a link can take a while. In the foreground this must not hold up the
    /// events of other downloads. In the background it must finish first, because iOS
    /// suspends Reel as soon as the last event is reported as handled.
    private func inTurn(_ work: @escaping @Sendable () async -> Void) async {
        if inBackground { await work() } else { Task { await work() } }
    }

    private func hasRoom(for plan: DownloadPlan) -> Bool { freeSpace() - plan.remainingBytes - plan.workingBytes >= settings.reserve }

    private func launch(_ id: String, _ plan: DownloadPlan, segments: [Int]) {
        guard let url = live[id]?.url, !segments.isEmpty else { return }
        backend.start(segments.map { segment in
            TransferRequest(key: TransferKey(downloadID: id, segment: segment, generation: plan.generation), url: url, range: segment == DownloadPlan.wholeFile ? nil : plan.range(of: segment),
                            total: plan.total, allowsCellular: !settings.wifiOnly)
        })
    }

    // MARK: Events

    private func handle(_ event: TransferEvent) async {
        switch event {
        case .progress(let key, let received):
            guard live[key.downloadID] != nil, let record = try? store.download(key.downloadID), let plan = record.plan, plan.generation == key.generation, !plan.completed.contains(key.segment) else { return }
            live[key.downloadID]?.received[key.segment] = received
            report(record, plan)
        case .finished(let key, let staged): await received(key, staged)
        case .failed(let key, let failure): await failed(key, failure)
        case .caughtUp: publisher.yield(.caughtUp)
        }
    }

    private func report(_ record: DownloadRecord, _ plan: DownloadPlan, force: Bool = false) {
        guard var state = live[record.id] else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - state.lastProgress > 0.4 else { return }
        state.lastProgress = now
        let bytes = plan.completedBytes + state.received.filter { !plan.completed.contains($0.key) }.values.reduce(0, +)
        state.meter.add(bytes, at: now)
        live[record.id] = state
        publisher.yield(.progress(DownloadProgress(versionID: record.versionID, received: bytes, total: plan.total, bytesPerSecond: state.meter.bytesPerSecond)))
    }

    private func received(_ key: TransferKey, _ staged: URL) async {
        guard let record = try? store.download(key.downloadID), var plan = record.plan, plan.generation == key.generation else {
            try? FileManager.default.removeItem(at: staged) // Cancelled or started over meanwhile.
            return
        }
        guard FileManager.default.fileExists(atPath: staged.path) else { return } // Already merged at launch.
        do {
            // Merged even when paused: these bytes are paid for.
            try absorb(staged, key.segment, key.downloadID, &plan)
            live[key.downloadID]?.received[key.segment] = nil
            live[key.downloadID]?.attempts[key.segment] = nil
            report(record, plan, force: true)
            if plan.isComplete { finalize(key.downloadID); await inTurn { await self.schedule() } }
        } catch { await fail(key.downloadID, Self.isDiskFull(error) ? .noSpace : .unknown) }
    }

    /// Adds one finished range to the partial file and records it.
    private func absorb(_ staged: URL, _ segment: Int, _ id: String, _ plan: inout DownloadPlan) throws {
        let target = paths.partialFile(id)
        if segment == DownloadPlan.wholeFile {
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: staged, to: target)
            if plan.total == 0 { plan.total = ReelPaths.size(of: target) ?? 0 }
        } else {
            try PartialFile.prepare(target, size: plan.total)
            try PartialFile.merge(staged, into: target, at: plan.range(of: segment).lowerBound)
        }
        plan.completed.insert(segment)
        guard var record = try store.download(id) else { return }
        record.plan = plan
        try store.save(record)
    }

    private func finalize(_ id: String) {
        guard let record = try? store.download(id), let plan = record.plan, let version = try? store.version(record.versionID),
              let playable = try? store.playable(version.playableID), let title = try? store.title(playable.titleID) else { return }
        let partial = paths.partialFile(id)
        guard Reconciler.check(partial, expectedSize: plan.total > 0 ? plan.total : nil) == .good, let size = ReelPaths.size(of: partial) else {
            try? set(id, .failed, issue: .corrupted)
            live[id] = nil
            publisher.yield(.failed(versionID: record.versionID, .corrupted))
            return
        }
        do {
            var name = version.filename
            if (name as NSString).pathExtension.isEmpty { name += "." + plan.container.preferredExtension }
            let relative = paths.freeDestination(ReelPaths.relativePath(title: title, playable: playable, filename: name))
            let destination = paths.media.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: partial, to: destination) // Same volume: instant, no copy.
            try store.save(LocalFile(versionID: record.versionID, relativePath: relative, size: size))
            live[id] = nil
            discard(id, keepRecord: false)
            publisher.yield(.changed)
            publisher.yield(.finished(versionID: record.versionID))
        } catch {
            try? set(id, .failed, issue: Self.isDiskFull(error) ? .noSpace : .unknown)
            live[id] = nil
            publisher.yield(.failed(versionID: record.versionID, .unknown))
        }
    }

    private func failed(_ key: TransferKey, _ failure: TransferFailure) async {
        let id = key.downloadID
        guard live[id] != nil, let record = try? store.download(id), record.state == .downloading, let plan = record.plan, plan.generation == key.generation, !plan.completed.contains(key.segment) else { return }
        live[id]?.received[key.segment] = nil
        switch failure {
        case .cancelled:
            // Either iOS stopped the request, or this is the late echo of our own
            // cancellation. `retry` tells them apart by looking at what is running.
            await retry(key)
        case .expired: await inTurn { await self.renew(id) }
        case .fileChanged: await fail(id, .fileChanged)
        case .noSpace: await fail(id, .noSpace)
        case .wrongContent, .server, .rateLimited, .network:
            let attempt = (live[id]?.attempts[key.segment] ?? 0) + 1
            live[id]?.attempts[key.segment] = attempt
            if attempt > 6 {
                // Persistent nonsense usually means the link leads elsewhere now.
                if failure == .wrongContent { await inTurn { await self.renew(id) }; return }
                await fail(id, failure == .network ? .network : failure == .rateLimited ? .rateLimited : .server)
                return
            }
            let delay = inBackground ? 0 : min(60, retryUnit * pow(2, Double(attempt - 1)))
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                await self?.retry(key)
            }
        }
    }

    private func retry(_ key: TransferKey) async {
        guard live[key.downloadID] != nil, live[key.downloadID]?.renewing == false, let record = try? store.download(key.downloadID), record.state == .downloading,
              let plan = record.plan, plan.generation == key.generation, !plan.completed.contains(key.segment) else { return }
        guard !(await backend.active().contains(key)) else { return }
        launch(key.downloadID, plan, segments: [key.segment])
    }

    /// Replaces a dead link and continues with the ranges still missing.
    private func renew(_ id: String) async {
        guard let state = live[id], !state.renewing else { return } // Many ranges expire together; one renewal serves all.
        guard state.renewals < 3 else { await fail(id, .sourceExpired); return }
        live[id]?.renewing = true
        live[id]?.renewals += 1
        await backend.cancel(downloadID: id)
        guard let record = try? store.download(id), let plan = record.plan, let source = try? store.source(versionID: record.versionID),
              let secret = secrets.source(source.id) else { await fail(id, .sourceExpired); return }
        do {
            let result = try await resolve(secret)
            guard live[id] != nil, (try store.download(id))?.state == .downloading else { return }
            guard try await matches(plan, result.file, id) else { await fail(id, .fileChanged); return }
            guard live[id] != nil, let fresh = try store.download(id), fresh.state == .downloading, let current = fresh.plan else { return }
            try secrets.set(result.secret, forSource: source.id)
            try secrets.set(result.file.url.absoluteString, for: SecretKey.resolved(id))
            live[id]?.url = result.file.url
            live[id]?.received = [:]
            live[id]?.renewing = false
            launch(id, current, segments: current.missing)
        } catch let error as ResolveError { await fail(id, error.issue) } catch { await fail(id, .unknown) }
    }

    /// Never mixes two different files: besides size and beginning, bytes that are
    /// already on disk are compared with what the new link serves at that place.
    private func matches(_ plan: DownloadPlan, _ file: ResolvedFile, _ id: String) async throws -> Bool {
        guard plan.describesSameFile(as: file) else { return false }
        guard plan.supportsRange, let segment = plan.completed.max() else { return true }
        let range = plan.range(of: segment)
        let sample = max(range.lowerBound, range.upperBound - 4096)..<range.upperBound
        return try await readRange(file.url, sample) == PartialFile.read(paths.partialFile(id), range: sample)
    }

    private static func isDiskFull(_ error: Error) -> Bool {
        let native = error as NSError
        let underlying = native.userInfo[NSUnderlyingErrorKey] as? NSError
        return [native, underlying].contains { ($0?.domain == NSPOSIXErrorDomain && $0?.code == 28) || ($0?.domain == NSCocoaErrorDomain && $0?.code == 640) }
    }
}
