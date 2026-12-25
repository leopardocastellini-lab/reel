import PhotosUI
import ReelCore
import SwiftUI
import UniformTypeIdentifiers

/// The one button that does the obvious next thing: play, download, or show progress.
struct MainAction: View {
    @Environment(AppModel.self) private var model
    let item: LibraryEntry
    let playable: PlayableItem
    var wide = false

    var body: some View {
        if playable.isDownloaded {
            Button { model.play(playable) } label: { Label(playLabel, systemImage: "play.fill") }
                .buttonStyle(PrimaryButton(wide: wide)).accessibilityIdentifier("play")
        } else if let version = playable.preferred {
            switch version.status {
            case .downloading, .resolving, .queued: ActiveDownloadButton(version: version, wide: wide)
            case .paused: Button { model.resume(version.id) } label: { Label("Resume Download", systemImage: "arrow.down.circle") }.buttonStyle(PrimaryButton(wide: wide))
            case .failed: Button { model.resume(version.id) } label: { Label("Try Again", systemImage: "arrow.clockwise") }.buttonStyle(PrimaryButton(wide: wide))
            default: Button { model.download([version.id]) } label: { Label(downloadLabel, systemImage: "arrow.down") }.buttonStyle(PrimaryButton(wide: wide)).accessibilityIdentifier("download")
            }
        }
    }

    private var playLabel: String {
        let code = playable.playable.episodeCode
        if playable.playable.isInProgress { return code.map { String(localized: "Resume \($0)") } ?? String(localized: "Resume") }
        return code.map { String(localized: "Play \($0)") } ?? String(localized: "Play")
    }

    private var downloadLabel: String { playable.playable.episodeCode.map { String(localized: "Download \($0)") } ?? String(localized: "Download") }
}

private struct ActiveDownloadButton: View {
    @Environment(AppModel.self) private var model
    let version: VersionItem
    let wide: Bool

    var body: some View {
        let progress = model.progress[version.id]
        Button { model.pause(version.id) } label: {
            HStack(spacing: 12) {
                ProgressRing(fraction: progress?.fraction ?? 0, lineWidth: 3).frame(width: 20, height: 20)
                if version.status == .downloading, let progress { Text(progress.fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit() } else if version.status == .queued { Text("Waiting") } else { Text("Preparing") }
                Image(systemName: "pause.fill").font(.subheadline)
            }
        }
        .buttonStyle(QuietButton(wide: wide)).accessibilityLabel("Pause download")
    }
}

struct TitleDetail: View {
    @Environment(AppModel.self) private var model
    let titleID: String

    var body: some View {
        if let item = model.snapshot.item(titleID) { TitleDetailContent(item: item) } else { ContentUnavailableView("No longer in your library", systemImage: "film") }
    }
}

private enum DetailSheet: Identifiable {
    case correct(playableID: String?), rename, replace(String)
    var id: String { switch self { case .correct(let id): "correct\(id ?? "")"; case .rename: "rename"; case .replace(let id): "replace\(id)" } }
}

private struct TitleDetailContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let item: LibraryEntry

    @State private var season: Int?
    @State private var sheet: DetailSheet?
    @State private var removing = false
    @State private var photo: PhotosPickerItem?
    @State private var pickingPhoto = false
    @State private var refreshing = false
    @State private var expanded = false

    private var isCompact: Bool { sizeClass == .compact }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                header
                if item.title.kind == .show { episodes }
                if let movie = item.playables.first, item.title.kind == .movie { VersionList(item: item, playable: movie, replace: { sheet = .replace($0) }).padding(.horizontal, Theme.margin(sizeClass)) }
                if !item.title.cast.isEmpty { cast }
                about.padding(.horizontal, Theme.margin(sizeClass))
            }
            .padding(.bottom, 60)
        }
        .ignoresSafeArea(edges: .top)
        .scrollIndicators(.hidden)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { menu } }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .correct(let id): MatchEditor(initial: item.title, playable: id.flatMap { id in item.playables.first { $0.id == id }?.playable } ?? item.playables.first?.playable) { title, season, episode in
                model.correct(item, playableID: id, to: title, season: season, episode: episode)
            }
            case .rename: RenameView(item: item)
            case .replace(let id): ReplaceSourceView(versionID: id)
            }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, picked in
            guard let picked else { return }
            Task {
                if let data = try? await picked.loadTransferable(type: Data.self), let name = ArtworkStore.shared.saveCustomPoster(data) { model.edit { try $0.mutateTitle(item.id) { $0.customPoster = name } } }
                photo = nil
            }
        }
        .confirmationDialog("Remove “\(item.title.displayTitle)” from your library?", isPresented: $removing, titleVisibility: .visible) { RemovalChoices(items: [item]) } message: { Text("Its watch history and place in collections are removed too.") }
    }

    // MARK: Header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            Backdrop(title: item.title, height: isCompact ? 460 : 540)
            HStack(alignment: .bottom, spacing: 30) {
                if !isCompact { Poster(title: item.title, width: 210).frame(width: 210).shadow(color: .black.opacity(0.35), radius: 22, y: 10) }
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.title.displayTitle).font(.system(size: isCompact ? 31 : 44, weight: .bold, design: .serif)).lineLimit(3).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 12) {
                        Text(item.facts)
                        if let rating = item.title.rating { Label(rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill").labelStyle(.titleAndIcon).imageScale(.small) }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    actions.padding(.top, 4)
                    if let overview = item.title.overview {
                        Text(overview).font(.body).foregroundStyle(.secondary).lineLimit(expanded ? nil : 3).frame(maxWidth: 680, alignment: .leading)
                            .contentShape(.rect).onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
                    }
                }
            }
            .padding(.horizontal, Theme.margin(sizeClass))
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if let next = item.nextUp { MainAction(item: item, playable: next, wide: isCompact) }
            Button { model.edit { try $0.mutateTitle(item.id) { $0.watchLater.toggle() } } } label: { Label("Watch Later", systemImage: item.title.watchLater ? "clock.fill" : "clock") }.buttonStyle(RoundIconButton(active: item.title.watchLater))
            Button { model.edit { try $0.mutateTitle(item.id) { $0.favorite.toggle() } } } label: { Label("Favorite", systemImage: item.title.favorite ? "heart.fill" : "heart") }.buttonStyle(RoundIconButton(active: item.title.favorite))
        }
    }

    private var menu: some View {
        Menu {
            Menu { CollectionPicker(titleIDs: [item.id]) } label: { Label("Collections", systemImage: "rectangle.stack") }
            Button { model.edit { try $0.setWatched(!item.isWatched, playableIDs: item.playables.map(\.id)) } } label: { Label(item.isWatched ? "Mark as Unwatched" : "Mark as Watched", systemImage: item.isWatched ? "circle" : "checkmark.circle") }
            Divider()
            Button { sheet = .correct(playableID: nil) } label: { Label("Correct Identification", systemImage: "magnifyingglass") }
            Button { refreshing = true; Task { await model.refreshMetadata([item.id]); refreshing = false } } label: { Label("Update Details", systemImage: "arrow.clockwise") }.disabled(refreshing)
            Button { sheet = .rename } label: { Label("Custom Title", systemImage: "pencil") }
            Button { pickingPhoto = true } label: { Label("Custom Poster", systemImage: "photo") }
            if item.title.customPoster != nil { Button { model.edit { try $0.mutateTitle(item.id) { $0.customPoster = nil } } } label: { Label("Restore Original Poster", systemImage: "photo.badge.arrow.down") } }
            Divider()
            let local = item.playables.flatMap(\.versions).filter { $0.file != nil }.map(\.id)
            if !local.isEmpty { Button { model.removeDownloads(local) } label: { Label(item.title.kind == .show ? "Remove All Downloads" : "Remove Download", systemImage: "arrow.down.circle.dotted") }.accessibilityIdentifier("removeDownload") }
            Button(role: .destructive) { removing = true } label: { Label("Remove from Library", systemImage: "trash") }
        } label: { if refreshing { ProgressView() } else { Label("More", systemImage: "ellipsis.circle") } }
            .accessibilityIdentifier("titleMenu")
    }

    // MARK: Episodes

    private var currentSeason: Int? { season ?? item.nextUp?.playable.season ?? item.seasons.first }

    private var episodes: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if item.seasons.count > 1 {
                    Menu { Picker("Season", selection: Binding(get: { currentSeason }, set: { season = $0 })) { ForEach(item.seasons, id: \.self) { Text("Season \($0)").tag(Int?.some($0)) } } } label: {
                        HStack(spacing: 6) { Text("Season \(currentSeason ?? 1)").font(.title3.weight(.semibold)); Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)) }
                    }
                    .foregroundStyle(.primary)
                } else { Text("Season \(currentSeason ?? 1)").font(.title3.weight(.semibold)) }
                Spacer()
                let missing = shown.filter { !$0.isDownloaded && $0.preferred?.download == nil }.compactMap { $0.preferred?.id }
                if missing.count > 1 { Button { model.download(missing) } label: { Label("Download Season", systemImage: "arrow.down.circle") }.font(.subheadline.weight(.medium)) }
            }
            LazyVStack(spacing: 4) {
                ForEach(shown) { episode in
                    EpisodeRow(item: item, episode: episode, correct: { sheet = .correct(playableID: episode.id) }, replace: { sheet = .replace($0) })
                }
            }
        }
        .padding(.horizontal, Theme.margin(sizeClass))
    }

    private var shown: [PlayableItem] { item.playables.filter { $0.playable.season == currentSeason } }

    // MARK: Cast and facts

    private var cast: some View {
        Shelf("Cast") {
            ForEach(Array(item.title.cast.enumerated()), id: \.offset) { _, member in
                VStack(alignment: .leading, spacing: 3) {
                    Text(member.name).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(member.role ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(width: 150, alignment: .leading)
            }
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let original = item.title.originalTitle, original != item.title.displayTitle { fact("Original title", original) }
            if let date = item.title.releaseDate { fact("Released", Format.date(date)) }
            if let language = item.title.originalLanguage { fact("Original language", Format.language(language)) }
            fact("Added", item.title.addedAt.formatted(date: .long, time: .omitted))
            if item.title.metadataState == .uncertain {
                Button { sheet = .correct(playableID: nil) } label: { Label("Is this the right title? Check it", systemImage: "questionmark.circle") }.font(.subheadline.weight(.medium)).padding(.top, 4)
            }
        }
    }

    private func fact(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) { Text(label).foregroundStyle(.secondary).frame(width: 130, alignment: .leading); Text(verbatim: value) }.font(.subheadline)
    }
}

private struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let item: LibraryEntry
    let episode: PlayableItem
    let correct: () -> Void
    let replace: (String) -> Void
    @State private var removing = false

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Artwork(address: episode.playable.stillURL ?? item.title.backdropURL, width: 200, symbol: "tv")
                .frame(width: sizeClass == .compact ? 112 : 176, height: sizeClass == .compact ? 63 : 99)
                .background(Theme.surface)
                .overlay(alignment: .bottom) { if episode.playable.isInProgress { ProgressLine(fraction: episode.playable.progress).padding(7) } }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if episode.playable.watched { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.secondary).accessibilityLabel("Watched") }
                    Text(verbatim: "\(episode.playable.episode.map { "\($0). " } ?? "")\(episode.playable.name ?? episode.playable.episodeCode ?? item.title.displayTitle)").font(.headline).lineLimit(1)
                }
                Text(facts).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if sizeClass != .compact, let overview = episode.playable.overview { Text(overview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                if let issue = episode.preferred?.download?.issue { IssueText(issue: issue) }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.vertical, 8)
        .contentShape(.rect)
        .onTapGesture { if episode.isDownloaded { model.play(episode) } }
        .contextMenu { menu }
        .confirmationDialog("Remove this episode from your library?", isPresented: $removing, titleVisibility: .visible) {
            if episode.isDownloaded { Button("Remove and Delete Files", role: .destructive) { model.removeEpisode(episode, deleteFiles: true) }; Button("Remove, Keep Files in Files App") { model.removeEpisode(episode, deleteFiles: false) } } else { Button("Remove from Library", role: .destructive) { model.removeEpisode(episode, deleteFiles: true) } }
        }
    }

    private var facts: String {
        var parts: [String] = []
        if let minutes = episode.playable.runtimeMinutes, minutes > 0 { parts.append(Format.runtime(minutes)) }
        if let version = episode.preferred { if !version.version.qualityLabel.isEmpty { parts.append(version.version.qualityLabel) }; if let size = version.file?.size ?? version.version.size { parts.append(Format.bytes(size)) } }
        return parts.joined(separator: "  ·  ")
    }

    @ViewBuilder private var trailing: some View {
        if episode.isDownloaded { Image(systemName: "play.fill").font(.title3).foregroundStyle(Theme.accent).frame(width: 44, height: 44).accessibilityLabel("Play") } else if let version = episode.preferred { DownloadControl(version: version) }
    }

    @ViewBuilder private var menu: some View {
        if episode.isDownloaded { Button { model.play(episode) } label: { Label("Play", systemImage: "play") } }
        Button { model.edit { try $0.setWatched(!episode.playable.watched, playableIDs: [episode.id]) } } label: { Label(episode.playable.watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: "checkmark.circle") }
        Button(action: correct) { Label("Correct Identification", systemImage: "magnifyingglass") }
        if let version = episode.preferred { Button { replace(version.id) } label: { Label("Replace Source", systemImage: "link") } }
        if episode.isDownloaded { Button { model.removeDownloads(episode.versions.filter { $0.file != nil }.map(\.id)) } label: { Label("Remove Download", systemImage: "arrow.down.circle.dotted") } }
        Button(role: .destructive) { removing = true } label: { Label("Remove from Library", systemImage: "trash") }
    }
}

struct IssueText: View {
    let issue: DownloadIssue
    var body: some View { Label { Text(issue.shortText) } icon: { Image(systemName: "exclamationmark.circle") }.font(.caption.weight(.medium)).foregroundStyle(.orange) }
}

/// Round button that starts, pauses, resumes or retries one download.
struct DownloadControl: View {
    @Environment(AppModel.self) private var model
    let version: VersionItem

    var body: some View {
        Button {
            switch version.status {
            case .saved: model.download([version.id])
            case .queued, .resolving, .downloading: model.pause(version.id)
            case .paused, .failed, .sourceExpired: version.download == nil ? model.download([version.id]) : model.resume(version.id)
            case .downloaded: break
            }
        } label: {
            ZStack {
                switch version.status {
                case .downloading, .resolving, .queued:
                    ProgressRing(fraction: model.progress[version.id]?.fraction ?? 0).frame(width: 28, height: 28)
                    Image(systemName: "pause.fill").font(.system(size: 10))
                case .paused: Image(systemName: "arrow.down.circle.dotted").font(.title2)
                case .failed, .sourceExpired: Image(systemName: "arrow.clockwise.circle").font(.title2)
                case .saved: Image(systemName: "arrow.down.circle").font(.title2)
                case .downloaded: Image(systemName: "checkmark.circle").font(.title2)
                }
            }
            .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(Theme.accent).hoverEffect(.highlight)
        .accessibilityLabel(label)
    }

    private var label: LocalizedStringKey {
        switch version.status {
        case .downloading, .resolving, .queued: "Pause download"
        case .paused: "Resume Download"
        case .failed, .sourceExpired: "Try Again"
        case .saved: "Download"
        case .downloaded: "Downloaded"
        }
    }
}

/// Files behind one film: quality, size, where they come from and what can be done with each.
private struct VersionList: View {
    @Environment(AppModel.self) private var model
    let item: LibraryEntry
    let playable: PlayableItem
    let replace: (String) -> Void
    @State private var importingSubtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(playable.versions.count > 1 ? "Versions" : "File").font(.title3.weight(.semibold))
            ForEach(playable.versions) { version in
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: version.version.qualityLabel.isEmpty ? version.version.filename : version.version.qualityLabel).font(.headline).lineLimit(1)
                        Text(facts(version)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if let issue = version.download?.issue {
                            IssueText(issue: issue)
                            Text(issue.explanation).font(.caption).foregroundStyle(.secondary)
                        } else if version.status == .sourceExpired { IssueText(issue: .sourceExpired) }
                    }
                    Spacer(minLength: 0)
                    if version.file != nil { Button { model.play(version: version) } label: { Image(systemName: "play.fill").font(.title3).frame(width: 44, height: 44) }.buttonStyle(.plain).foregroundStyle(Theme.accent).accessibilityLabel("Play") } else { DownloadControl(version: version) }
                    menu(version)
                }
                .padding(16).card()
            }
        }
        .fileImporter(isPresented: Binding(get: { importingSubtitle != nil }, set: { if !$0 { importingSubtitle = nil } }), allowedContentTypes: ["srt", "ass", "ssa", "vtt"].compactMap { UTType(filenameExtension: $0) }) { result in
            if let id = importingSubtitle, let url = try? result.get(), let version = playable.versions.first(where: { $0.id == id }) { model.addSubtitle(url, to: version) }
        }
    }

    private func facts(_ version: VersionItem) -> String {
        var parts: [String] = []
        if let size = version.file?.size ?? version.version.size { parts.append(Format.bytes(size)) }
        if let audio = version.version.audio { parts.append(audio) }
        if !version.version.languages.isEmpty { parts.append(version.version.languages.map(Format.language).joined(separator: ", ")) }
        if let source = version.source { parts.append(String(localized: "from \(source.host)")) }
        return parts.joined(separator: "  ·  ")
    }

    private func menu(_ version: VersionItem) -> some View {
        Menu {
            if let url = model.fileURL(version) {
                ShareLink(item: url) { Label("Open in Another App", systemImage: "square.and.arrow.up") }
                Button { importingSubtitle = version.id } label: { Label("Add Subtitles", systemImage: "captions.bubble") }
            }
            Button { replace(version.id) } label: { Label("Replace Source", systemImage: "link") }
            if version.download != nil { Button(role: .destructive) { model.cancel(version.id) } label: { Label("Cancel Download", systemImage: "xmark") } }
            if version.file != nil { Button { model.removeDownloads([version.id]) } label: { Label("Remove Download", systemImage: "arrow.down.circle.dotted") } }
        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect) }
            .accessibilityLabel("More")
    }
}

private struct RenameView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: LibraryEntry
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form { Section { TextField(item.title.title, text: $name) } footer: { Text("Leave empty to use the original title.") } }
                .navigationTitle("Custom Title").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { let name = name.trimmingCharacters(in: .whitespaces); model.edit { try $0.mutateTitle(item.id) { $0.customTitle = name.isEmpty ? nil : name } }; dismiss() } }
                }
        }
        .onAppear { name = item.title.customTitle ?? "" }
        .presentationDetents([.medium])
    }
}

/// Accepts a new link for an existing item. Everything else about the item stays.
struct ReplaceSourceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let versionID: String
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Copy the link of another stream in Stremio, then paste it here. Details, history and collections stay as they are.").foregroundStyle(.secondary)
                HStack {
                    TextField("https://", text: $text).textFieldStyle(.roundedBorder).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { items in let link = items.first ?? ""; Task { @MainActor in submit(link) } }.buttonBorderShape(.capsule)
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Replace Source").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Continue") { submit(text) }.disabled(text.isEmpty) }
            }
        }
        .presentationDetents([.medium])
    }

    private func submit(_ link: String) {
        guard !link.isEmpty else { return }
        dismiss()
        Task { try? await Task.sleep(for: .milliseconds(500)); model.beginImport(text: link, replacing: versionID) }
    }
}
