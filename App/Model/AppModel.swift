import Network
import ReelCore
import SwiftUI
import UserNotifications

enum LibrarySection: Hashable {
    case home, movies, shows, downloads, watchLater, favorites, collections, collection(String), settings
}

struct Toast: Equatable, Identifiable {
    let id = UUID()
    var text: String
    var symbol: String
}

struct PlayerRequest: Identifiable, Equatable {
    var titleID: String
    var playableID: String
    var versionID: String
    var url: URL
    var subtitles: [URL]
    var id: String { versionID }
}

struct StorageUsage: Equatable {
    var total: Int64 = 0
    var free: Int64 = 0
    var videos: Int64 = 0
    var artwork: Int64 = 0
    var temporary: Int64 = 0
    var reel: Int64 { videos + artwork + temporary }
}

enum AccountStatus: Equatable {
    case notConnected, checking, connected(RealDebridAccount), invalid, unreachable
}

/// The single source of truth for the interface.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    // Interface state
    var section: LibrarySection? = .home { didSet { if section != oldValue { path = [] } } }
    var path: [String] = []
    var importSession: ImportSession?
    var player: PlayerRequest?
    private(set) var toast: Toast?

    // Data
    private(set) var snapshot = LibrarySnapshot()
    private(set) var progress: [String: DownloadProgress] = [:]
    private(set) var account = AccountStatus.notConnected
    private(set) var hasTMDBKey = false
    private(set) var startupError: String?
    private(set) var isLoaded = false

    // Services
    @ObservationIgnored private(set) var store: LibraryStore?
    @ObservationIgnored private(set) var paths: ReelPaths?
    @ObservationIgnored private(set) var secrets: any SecretStore = KeychainSecretStore()
    @ObservationIgnored private(set) var policy = LinkPolicy.standard
    @ObservationIgnored private var apiBase = URL(string: "https://api.real-debrid.com/rest/1.0/")!
    @ObservationIgnored let transport = URLSessionTransport()
    @ObservationIgnored private var coordinator: DownloadCoordinator?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    private init() {}

    func log(_ message: String) { EventLog.shared.add(message) }

    // MARK: Lifecycle

    func start() {
        Preference.register()
        do {
            let files = FileManager.default
            var media = try files.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            var support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Reel", isDirectory: true)
            var session = "app.reel.downloads"
            #if DEBUG
            configureForTesting(&media, &support, &session)
            #endif
            let paths = try ReelPaths(media: media, support: support)
            let store = try LibraryStore(path: paths.database.path)
            self.paths = paths
            self.store = store
            ArtworkStore.shared.folder = paths.artwork
            let report = try Reconciler.run(store: store, paths: paths)
            if !report.missing.isEmpty || !report.damaged.isEmpty { log("Reconciled \(report.missing.count) missing and \(report.damaged.count) damaged files") }
            let backend = URLSessionTransferBackend(configuration: URLSessionTransferBackend.backgroundConfiguration(identifier: session), staging: paths.staging)
            let coordinator = DownloadCoordinator(store: store, secrets: secrets, paths: paths, backend: backend, settings: Preference.downloadSettings,
                                                  freeSpace: { AppModel.freeSpace(at: media) },
                                                  resolve: { secret in try await AppModel.shared.resolver().resolve(secret) },
                                                  readRange: { url, range in try await AppModel.shared.resolver().read(url, range: range) })
            self.coordinator = coordinator
            startupError = nil
            reload()
            Task { for await update in coordinator.updates { receive(update) } }
            let inBackground = UIApplication.shared.applicationState == .background
            Task { await coordinator.start(inBackground: inBackground) }
        } catch {
            log("Start failed: \(error)")
            startupError = "\(error)"
        }
        isLoaded = true
        hasTMDBKey = secrets.string(for: SecretKey.tmdbKey)?.isEmpty == false
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await AppModel.shared.coordinator?.retryTransientFailures() }
        }
        monitor.start(queue: .global(qos: .utility))
        Task { await refreshAccount() }
    }

    #if DEBUG
    /// Automated tests run against a local server and an empty library.
    private func configureForTesting(_ media: inout URL, _ support: inout URL, _ session: inout String) {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["REEL_TEST_SERVER"], let base = URL(string: server) else { return }
        policy = LinkPolicy(allowLoopback: true)
        apiBase = base.appendingPathComponent("rest/1.0/", isDirectory: true)
        let run = environment["REEL_TEST_RUN"] ?? "default"
        media.appendPathComponent("Test-\(run)", isDirectory: true)
        support.appendPathComponent("Test-\(run)", isDirectory: true)
        session += ".\(run)"
        secrets = KeychainSecretStore(service: "reel-test-\(run)")
        UserDefaults.standard.set(true, forKey: Preference.onboarded)
        UserDefaults.standard.set(false, forKey: Preference.notify)
        UserDefaults.standard.set(false, forKey: Preference.wifiOnly)
    }
    #endif

    func becameActive() {
        guard let store, let paths else { return }
        // Files may have been removed in the Files app while Reel was away.
        if let report = try? Reconciler.run(store: store, paths: paths), !report.missing.isEmpty || !report.damaged.isEmpty { reload() }
        Task { await coordinator?.enterForeground(); await coordinator?.retryTransientFailures() }
    }

    func enteredBackground() {
        var task = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        // iOS ends apps that overstay their background time, so the task is given back in any case.
        task = UIApplication.shared.beginBackgroundTask(withName: "Hand over downloads") { MainActor.assumeIsolated { end() } }
        Task {
            await coordinator?.enterBackground()
            end()
        }
    }

    private func receive(_ update: DownloadUpdate) {
        switch update {
        case .progress(let value): progress[value.versionID] = value
        case .changed: reload()
        case .finished(let id):
            progress[id] = nil
            reload()
            finished(versionID: id)
        case .failed(let id, let issue):
            progress[id] = nil
            log("Download failed: \(issue.rawValue)")
            reload()
            if let found = snapshot.locate(versionID: id) { notify(title: found.item.title.displayTitle, body: String(localized: issue.shortText), titleID: found.item.id) }
        case .caughtUp:
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }

    private func finished(versionID: String) {
        guard let found = snapshot.locate(versionID: versionID) else { return }
        let name = [found.item.title.displayTitle, found.playable.playable.episodeCode].compactMap { $0 }.joined(separator: " · ")
        if UIApplication.shared.applicationState == .active { show(Toast(text: String(localized: "\(name) is ready to watch offline"), symbol: "checkmark.circle")) } else {
            notify(title: name, body: String(localized: "Ready to watch offline"), titleID: found.item.id)
        }
    }

    private func notify(title: String, body: String, titleID: String) {
        guard UserDefaults.standard.bool(forKey: Preference.notify), UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["titleID": titleID]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func reload() {
        guard let store else { return }
        do { snapshot = try store.snapshot() } catch { log("Library could not be read: \(error)") }
    }

    /// Runs a database change and refreshes the interface.
    func edit(_ change: (LibraryStore) throws -> Void) {
        guard let store else { return }
        do { try change(store) } catch {
            log("Change failed: \(error)")
            show(Toast(text: String(localized: "That change could not be saved."), symbol: "exclamationmark.triangle"))
        }
        reload()
    }

    func show(_ toast: Toast) {
        self.toast = toast
        UIAccessibility.post(notification: .announcement, argument: toast.text)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled { self.toast = nil }
        }
    }

    // MARK: Opening links

    func open(_ url: URL) {
        guard let text = AppLink.sharedText(in: url) else { return }
        beginImport(text: text)
    }

    func beginImport(text: String, replacing versionID: String? = nil) {
        player = nil // An import must be visible even while something is playing.
        let session = ImportSession(text: text, replacing: versionID, model: self)
        // A sheet that is already open has to close before the next can appear.
        if importSession == nil { importSession = session } else {
            importSession = nil
            Task { try? await Task.sleep(for: .milliseconds(450)); importSession = session }
        }
    }

    func finishedImport(_ result: ImportResult, download: Bool, replaced: Bool) {
        reload()
        importSession = nil
        guard let found = snapshot.locate(versionID: result.versionID) else { return }
        for address in [found.item.title.posterURL, found.item.title.backdropURL, found.playable.playable.stillURL].compactMap({ $0 }) { Task { await ArtworkStore.shared.stored(address) } }
        let name = found.item.title.displayTitle
        if download {
            show(Toast(text: String(localized: "Downloading \(name)"), symbol: "arrow.down.circle"))
            self.download([result.versionID])
        } else { show(Toast(text: replaced ? String(localized: "Source replaced for \(name)") : String(localized: "\(name) added to your library"), symbol: "checkmark.circle")) }
    }

    func reveal(titleID: String?) {
        guard let titleID, snapshot.item(titleID) != nil else { return }
        section = .home
        path = [titleID]
    }

    // MARK: Services

    func resolver() -> SourceResolver { SourceResolver(transport: transport, realDebrid: realDebrid(), policy: policy) }

    private func realDebrid(token: String? = nil) -> RealDebridClient? {
        guard let token = token ?? secrets.string(for: SecretKey.realDebridToken), !token.isEmpty else { return nil }
        return RealDebridClient(token: token, transport: transport, base: apiBase)
    }

    var metadata: MetadataService {
        MetadataService(tmdbKey: secrets.string(for: SecretKey.tmdbKey), language: UserDefaults.standard.string(forKey: Preference.language) ?? "en-US", transport: transport)
    }

    func refreshAccount() async {
        guard let client = realDebrid() else { account = .notConnected; return }
        if case .connected = account {} else { account = .checking }
        account = await Self.status(client)
    }

    private static func status(_ client: RealDebridClient) async -> AccountStatus {
        do { return .connected(try await client.account()) } catch let error as RealDebridError {
            return error == .invalidToken || error == .accountLocked ? .invalid : .unreachable
        } catch { return .unreachable }
    }

    /// Stores a token only after Real-Debrid accepted it.
    func connect(token: String) async -> AccountStatus {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client = realDebrid(token: token) else { return .invalid }
        let result = await Self.status(client)
        guard case .connected = result else { return result }
        do { try secrets.set(token, for: SecretKey.realDebridToken) } catch { log("Keychain refused the token: \(error)"); return .unreachable }
        account = result
        await coordinator?.retryTransientFailures()
        return result
    }

    func disconnect() {
        try? secrets.set(nil as String?, for: SecretKey.realDebridToken)
        account = .notConnected
    }

    func setTMDBKey(_ key: String) async -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { try? secrets.set(nil as String?, for: SecretKey.tmdbKey); hasTMDBKey = false; return true }
        do {
            try await TMDBProvider(key: key, transport: transport).validate()
            try secrets.set(key, for: SecretKey.tmdbKey)
            hasTMDBKey = true
            return true
        } catch { return false }
    }

    // MARK: Downloads

    func applyDownloadSettings() { Task { await coordinator?.apply(Preference.downloadSettings) } }

    func download(_ versionIDs: [String]) {
        if UserDefaults.standard.bool(forKey: Preference.notify) { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        Task { for id in versionIDs { await coordinator?.enqueue(versionID: id) } }
    }

    func pause(_ versionID: String) { Task { await coordinator?.pause(versionID) } }
    func resume(_ versionID: String) { Task { await coordinator?.resume(versionID) } }
    func cancel(_ versionID: String) { progress[versionID] = nil; Task { await coordinator?.cancel(versionID) } }
    func pauseAll() { Task { await coordinator?.pauseAll() } }
    func resumeAll() { Task { await coordinator?.resumeAll() } }
    func moveToFront(_ versionID: String) { Task { await coordinator?.moveToFront(versionID) } }

    /// Deletes local files only. Entry, metadata, source and history stay, and
    /// nothing is ever deleted from Real-Debrid.
    func removeDownloads(_ versionIDs: [String]) {
        guard let store, let paths else { return }
        var freed: Int64 = 0
        for id in versionIDs {
            guard let file = try? store.file(versionID: id) else { continue }
            do {
                try paths.delete(file)
                try store.removeFile(versionID: id)
                freed += file.size
            } catch { log("A download could not be removed: \(error)") }
        }
        reload()
        if freed > 0 { show(Toast(text: String(localized: "\(freed.formatted(.byteCount(style: .file))) freed. Still in your library."), symbol: "trash")) }
    }

    /// Removes entries from the library. The caller decides what happens to files.
    func removeFromLibrary(titleIDs: [String], deleteFiles: Bool) {
        guard let store, let paths else { return }
        let items = titleIDs.compactMap { snapshot.item($0) }
        path.removeAll { titleIDs.contains($0) }
        Task {
            for item in items {
                for version in item.playables.flatMap(\.versions) {
                    if version.download != nil { await coordinator?.cancel(version.id) }
                    if deleteFiles, let file = version.file { try? paths.delete(file) }
                    if let source = version.source { try? secrets.set(nil as SourceSecret?, forSource: source.id) }
                }
                _ = try? store.removeTitle(item.id)
            }
            reload()
        }
    }

    func removeEpisode(_ item: PlayableItem, deleteFiles: Bool) {
        guard let store, let paths else { return }
        Task {
            for version in item.versions {
                if version.download != nil { await coordinator?.cancel(version.id) }
                if deleteFiles, let file = version.file { try? paths.delete(file) }
                if let source = version.source { try? secrets.set(nil as SourceSecret?, forSource: source.id) }
            }
            try? store.removePlayable(item.id)
            reload()
        }
    }

    // MARK: Playing

    func play(_ playable: PlayableItem) {
        guard let paths, let found = snapshot.locate(playableID: playable.id), let version = found.playable.versions.first(where: { $0.file != nil }), let file = version.file else { return }
        play(found.item, found.playable, version, file, paths)
    }

    func play(version: VersionItem) {
        guard let paths, let file = version.file, let found = snapshot.locate(versionID: version.id) else { return }
        play(found.item, found.playable, version, file, paths)
    }

    private func play(_ item: LibraryEntry, _ playable: PlayableItem, _ version: VersionItem, _ file: LocalFile, _ paths: ReelPaths) {
        let url = paths.url(for: file)
        guard Reconciler.check(url, expectedSize: file.size) == .good else {
            edit { try $0.removeFile(versionID: version.id) }
            show(Toast(text: String(localized: "The file is missing or damaged. Download it again."), symbol: "exclamationmark.triangle"))
            return
        }
        player = PlayerRequest(titleID: item.id, playableID: playable.id, versionID: version.id, url: url, subtitles: paths.subtitles(for: file))
    }

    func nextEpisode(after playableID: String) -> PlayableItem? {
        guard let found = snapshot.locate(playableID: playableID), let next = found.item.following(playableID), next.isDownloaded else { return nil }
        return next
    }

    func recordPlayback(_ playableID: String, position: Double, duration: Double) {
        guard duration > 0 else { return }
        edit { try $0.recordPlayback(playableID: playableID, position: position, duration: duration) }
    }

    func fileURL(_ version: VersionItem) -> URL? { version.file.flatMap { file in paths?.url(for: file) } }

    func addSubtitle(_ url: URL, to version: VersionItem) {
        guard let paths, let file = version.file else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            _ = try paths.addSubtitle(url, to: file)
            show(Toast(text: String(localized: "Subtitles added"), symbol: "captions.bubble"))
        } catch { show(Toast(text: String(localized: "The subtitles could not be added."), symbol: "exclamationmark.triangle")) }
    }

    // MARK: Metadata

    func refreshMetadata(_ titleIDs: [String]) async {
        var failures = 0
        for id in titleIDs {
            guard let item = snapshot.item(id), let fresh = try? await metadata.refresh(item.title) else { failures += 1; continue }
            edit { try $0.update(fresh) }
            for address in [fresh.posterURL, fresh.backdropURL].compactMap({ $0 }) { await ArtworkStore.shared.stored(address) }
            for season in item.seasons {
                guard let episodes = try? await metadata.episodes(of: fresh, season: season) else { continue }
                edit { store in
                    for var playable in item.playables.map(\.playable) where playable.season == season {
                        guard let details = episodes.first(where: { $0.episode == playable.episode }) else { continue }
                        playable.apply(details)
                        try store.update(playable)
                        if let still = details.stillURL { Task { await ArtworkStore.shared.stored(still) } }
                    }
                }
            }
        }
        if failures > 0 { show(Toast(text: String(localized: "Some details could not be updated."), symbol: "wifi.exclamationmark")) }
    }

    /// Moves everything in `item`, or a single episode, to the title it really is.
    func correct(_ item: LibraryEntry, playableID: String?, to title: MediaTitle, season: Int?, episode: Int?) {
        var target: String?
        edit { store in
            if let playableID { target = try store.reassign(playableID: playableID, to: title, season: title.kind == .show ? season ?? 1 : nil, episode: title.kind == .show ? episode ?? 1 : nil) } else {
                for playable in item.playables {
                    target = try store.reassign(playableID: playable.id, to: title, season: title.kind == .show ? playable.playable.season ?? season ?? 1 : nil,
                                                episode: title.kind == .show ? playable.playable.episode ?? episode ?? 1 : nil)
                }
            }
        }
        if let target {
            if path.last == item.id, target != item.id { path[path.count - 1] = target }
            Task { await refreshMetadata([target]) }
        }
    }

    // MARK: Storage

    nonisolated static func freeSpace(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first value counts space iOS can reclaim, but is 0 on some volumes.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return Int64(values?.volumeAvailableCapacity ?? 0)
    }

    var freeSpace: Int64 { paths.map { Self.freeSpace(at: $0.media) } ?? 0 }

    func storageUsage() async -> StorageUsage {
        guard let paths else { return StorageUsage() }
        return await Task.detached {
            var usage = StorageUsage()
            usage.total = Int64((try? paths.media.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity ?? 0)
            usage.free = Self.freeSpace(at: paths.media)
            usage.videos = ReelPaths.allocatedSize(of: paths.media)
            usage.artwork = ReelPaths.allocatedSize(of: paths.artwork)
            usage.temporary = ReelPaths.allocatedSize(of: paths.partial) + ReelPaths.allocatedSize(of: paths.staging)
            return usage
        }.value
    }

    /// Cancels unfinished downloads and removes their partial data.
    func clearTemporaryFiles() async {
        for version in snapshot.items.flatMap(\.playables).flatMap(\.versions) where version.download != nil { await coordinator?.cancel(version.id) }
        if let store, let paths { _ = try? Reconciler.run(store: store, paths: paths) }
        progress = [:]
        reload()
    }
}

extension DownloadIssue {
    var shortText: LocalizedStringResource {
        switch self {
        case .network: "No connection"
        case .server: "The server had a problem"
        case .rateLimited: "Limit reached, try again later"
        case .noSpace: "Not enough space"
        case .sourceExpired: "Source needs to be replaced"
        case .notMedia: "This link is not a video"
        case .placeholder: "The source is not ready"
        case .accountMissing: "Connect Real-Debrid"
        case .accountInvalid: "Real-Debrid rejected the token"
        case .accountNotPremium: "Real-Debrid subscription needed"
        case .refused: "Real-Debrid refused this file"
        case .fileChanged: "The file changed at the source"
        case .corrupted: "The file arrived damaged"
        case .unknown: "Something went wrong"
        }
    }

    /// What happened and what to do about it.
    var explanation: LocalizedStringResource {
        switch self {
        case .network: "Reel continues by itself when you are back online."
        case .server: "The server did not answer properly. Try again in a few minutes."
        case .rateLimited: "Real-Debrid or the source is limiting requests. Wait a little, then try again."
        case .noSpace: "Remove some downloads, or lower the reserve in Settings, then try again."
        case .sourceExpired: "This link no longer works and no fresh one could be made. Replace the source with a new link."
        case .notMedia: "The address returned a web page or something else that is not a video file."
        case .placeholder: "The add-on answered with a notice instead of the video. Play the stream once in Stremio, or pick another one."
        case .accountMissing: "This source needs your Real-Debrid account. Add your token in Settings."
        case .accountInvalid: "Your token expired or was revoked. Enter a new one in Settings."
        case .accountNotPremium: "Your Real-Debrid subscription is not active."
        case .refused: "Real-Debrid does not serve this file. Choose a different source."
        case .fileChanged: "The source now offers a different file. Trying again starts from the beginning."
        case .corrupted: "The finished file could not be recognised as a video. Trying again starts from the beginning."
        case .unknown: "Try again. If it keeps happening, look at Diagnostics in Settings."
        }
    }
}
