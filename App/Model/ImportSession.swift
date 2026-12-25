import ReelCore
import SwiftUI

/// Everything behind one import screen.
@MainActor @Observable
final class ImportSession: Identifiable {
    enum Phase: Equatable {
        case working
        case ready
        case choosing([FileChoice])
        /// The link could not be checked. If `canSave`, it can still be kept for later.
        case failed(DownloadIssue, canSave: Bool)
        case rejected(LinkKind?)
    }

    let id = UUID()
    let text: String
    /// Set when the link should replace the source of an existing version.
    let replacing: String?

    private(set) var phase = Phase.working
    private(set) var link: IncomingLink?
    private(set) var file: ResolvedFile?
    private(set) var release = ReleaseName()
    private(set) var isIdentifying = true
    private(set) var duplicate = DuplicateMatch.none
    var title = MediaTitle(kind: .movie, title: "")
    var season: Int?
    var episode: Int?
    private var details: EpisodeMetadata?
    private var secret: SourceSecret?
    private unowned let model: AppModel

    init(text: String, replacing: String?, model: AppModel) {
        self.text = text
        self.replacing = replacing
        self.model = model
    }

    func run() async {
        guard phase == .working, link == nil else { return }
        guard let link = try? LinkParser.parse(text) else { phase = .rejected(nil); return }
        self.link = link
        guard link.kind.isImportable else { phase = .rejected(link.kind); return }
        do { _ = try model.policy.validate(link.url) } catch { phase = .rejected(nil); return }
        if let name = link.suggestedName {
            apply(ReleaseName.parse(name)) // Something meaningful is on screen before any request finishes.
            async let identified: Void = identify()
            async let resolved: Void = resolve(link)
            _ = await (identified, resolved)
        } else {
            await resolve(link)
            if let file { apply(ReleaseName.parse(file.filename)); await identify() }
        }
        isIdentifying = false
        findDuplicate()
    }

    private func apply(_ release: ReleaseName) {
        self.release = release
        title = MediaTitle(kind: release.isSeries ? .show : .movie, title: release.title, year: release.year)
        season = release.isSeries ? release.season ?? 1 : nil
        episode = release.isSeries ? release.episode ?? 1 : nil
    }

    private func identify() async {
        isIdentifying = true
        let found = await model.metadata.identify(release)
        if found.metadataState != .missing { title = found }
        await loadEpisode()
        isIdentifying = false
        if let poster = title.posterURL { await ArtworkStore.shared.stored(poster) }
        if let backdrop = title.backdropURL { await ArtworkStore.shared.stored(backdrop) }
    }

    private func loadEpisode() async {
        details = nil
        guard title.kind == .show, let season, let episode else { return }
        details = (try? await model.metadata.episodes(of: title, season: season))?.first { $0.episode == episode }
    }

    var episodeName: String? { details?.name }

    private func resolve(_ link: IncomingLink) async {
        do { accept(try await model.resolver().resolve(link)) } catch let error as ResolveError { handle(error, link) } catch { phase = .failed(.unknown, canSave: true) }
    }

    private func accept(_ result: (file: ResolvedFile, secret: SourceSecret)) {
        file = result.file
        secret = result.secret
        phase = .ready
    }

    private func handle(_ error: ResolveError, _ link: IncomingLink) {
        model.log("Import: \(error.issue.rawValue) from \(Redactor.displayHost(link.url))")
        if case .needsChoice(let choices) = error { phase = .choosing(choices); return }
        // Problems that may pass, or that a token fixes, do not lose the link.
        let canSave: Bool
        switch error {
        case .notMedia, .link, .unsupported, .tooManyRedirects: canSave = false
        default: canSave = link.suggestedName != nil
        }
        phase = .failed(error.issue, canSave: canSave)
    }

    func choose(_ choice: FileChoice) async {
        guard let link else { return }
        phase = .working
        do {
            accept(try await model.resolver().resolve(choice, from: secret ?? SourceSecret(url: link.url.absoluteString)))
            if let file { apply(ReleaseName.parse(file.filename)); await identify(); findDuplicate() }
        } catch { phase = .failed((error as? ResolveError)?.issue ?? .unknown, canSave: false) }
    }

    /// Uses a title the person picked by hand.
    func correct(_ title: MediaTitle, season: Int?, episode: Int?) async {
        self.title = title
        self.title.metadataState = .confirmed
        self.season = title.kind == .show ? season ?? 1 : nil
        self.episode = title.kind == .show ? episode ?? 1 : nil
        await loadEpisode()
        findDuplicate()
    }

    // MARK: Saving

    private var draft: ImportDraft? {
        guard let link else { return nil }
        let secret = self.secret ?? provisionalSecret(link)
        let kind: SourceKind
        switch link.kind {
        case .resolver: kind = .resolver
        case .realDebridDownload, .realDebridLink: kind = .realDebrid
        default: kind = secret.stableLink == nil ? .direct : .realDebrid
        }
        var draft = ImportDraft(title: title, filename: file?.filename ?? link.suggestedName ?? title.title, size: file?.size, sourceKind: kind, host: Redactor.displayHost(link.url), identity: secret.identity)
        draft.season = title.kind == .show ? season : nil
        draft.episode = title.kind == .show ? episode : nil
        draft.lastEpisode = title.kind == .show && release.episode == episode ? release.lastEpisode : nil
        draft.episodeDetails = details
        return draft
    }

    private func provisionalSecret(_ link: IncomingLink) -> SourceSecret {
        var secret = SourceSecret(url: link.url.absoluteString, filename: link.suggestedName)
        if case .resolver(let info) = link.kind { secret.resolver = info }
        if link.kind == .realDebridLink { secret.stableLink = secret.url }
        return secret
    }

    private func findDuplicate() {
        guard replacing == nil, let draft else { return }
        duplicate = (try? model.store?.findDuplicate(of: draft)) ?? .none
    }

    var canSave: Bool {
        guard !title.displayTitle.isEmpty else { return false }
        switch phase {
        case .ready: return true
        case .failed(_, let canSave): return canSave
        default: return false
        }
    }

    /// Writes the entry. The address goes to the Keychain before the database refers to it.
    func save(replacing versionID: String? = nil, download: Bool) -> Bool {
        guard let draft, let link, let store = model.store else { return false }
        do {
            let target = versionID ?? replacing
            let old = target.flatMap { try? store.source(versionID: $0) }
            let result = try store.importMedia(draft, mode: target.map { .replaceSource(versionID: $0) } ?? .add)
            do { try model.secrets.set(secret ?? provisionalSecret(link), forSource: result.sourceID) } catch {
                if target == nil { try? store.removeVersion(result.versionID) } // Never keep an entry whose source was lost.
                throw error
            }
            if let old { try? model.secrets.set(nil as SourceSecret?, forSource: old.id) }
            model.finishedImport(result, download: download, replaced: target != nil)
            return true
        } catch {
            model.log("Import could not be saved: \(error)")
            model.show(.init(text: String(localized: "The item could not be saved."), symbol: "exclamationmark.triangle"))
            return false
        }
    }
}
