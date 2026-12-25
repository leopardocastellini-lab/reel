import ReelCore
import SwiftUI

struct ImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Bindable var session: ImportSession
    @State private var correcting = false

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background.ignoresSafeArea()
            switch session.phase {
            case .rejected(let kind): rejection(kind)
            case .choosing(let choices): chooser(choices)
            case .failed(let issue, false): message(symbol: "exclamationmark.triangle", title: Text(issue.shortText), detail: Text(issue.explanation))
            default: content
            }
        }
        .task { await session.run() }
        .sheet(isPresented: $correcting) {
            MatchEditor(initial: session.title, playable: nil, season: session.season, episode: session.episode) { title, season, episode in Task { await session.correct(title, season: season, episode: episode) } }
        }
        .interactiveDismissDisabled(session.phase == .working)
    }

    // MARK: Main content

    private var content: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Backdrop(title: session.title, height: sizeClass == .compact ? 190 : 250)
                    HStack(alignment: .top, spacing: 22) {
                        Poster(title: session.title, width: 130).frame(width: sizeClass == .compact ? 104 : 136).shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(session.title.displayTitle.isEmpty ? String(localized: "Reading link…") : session.title.displayTitle).font(.system(.title, design: .serif, weight: .bold)).lineLimit(3).accessibilityIdentifier("importTitle")
                            Text(facts).font(.subheadline).foregroundStyle(.secondary)
                            if let original = session.title.originalTitle, original != session.title.displayTitle { Text(verbatim: original).font(.subheadline).italic().foregroundStyle(.secondary) }
                            Button { correcting = true } label: { Label(session.title.metadataState == .uncertain ? "Is this right? Check it" : "Not the right title?", systemImage: "magnifyingglass") }
                                .font(.footnote.weight(.medium)).foregroundStyle(session.title.metadataState == .uncertain ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).padding(.top, 2).disabled(session.isIdentifying)
                        }
                        .redacted(reason: session.isIdentifying && session.title.metadataState == .missing ? .placeholder : [])
                    }
                    .padding(.horizontal, 26).padding(.top, -80)
                    VStack(alignment: .leading, spacing: 20) {
                        if let overview = session.title.overview { Text(overview).font(.subheadline).foregroundStyle(.secondary).lineLimit(4) }
                        notices
                        fileFacts
                    }
                    .padding(.horizontal, 26)
                }
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
            footer
        }
        .animation(.snappy(duration: 0.3), value: session.phase)
    }

    private var facts: String {
        var parts: [String] = []
        if session.title.kind == .show, let season = session.season, let episode = session.episode { parts.append(String(localized: "Season \(season), Episode \(episode)")); if let name = session.episodeName { parts.append(name) } } else { parts.append(String(localized: "Movie")) }
        if let year = session.title.year { parts.append(String(year)) }
        if let minutes = session.title.runtimeMinutes, minutes > 0 { parts.append(Format.runtime(minutes)) }
        return parts.joined(separator: "  ·  ")
    }

    @ViewBuilder private var notices: some View {
        if let promised = session.file?.mismatchedName {
            notice("The source delivered a different episode than expected.", detail: promised)
        }
        if case .failed(let issue, true) = session.phase {
            VStack(alignment: .leading, spacing: 5) { Label { Text(issue.shortText) } icon: { Image(systemName: "exclamationmark.circle") }.font(.headline).foregroundStyle(.orange); Text(issue.explanation).font(.subheadline).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16).card()
        }
        if let size = session.file?.size, size + (Int64(UserDefaults.standard.integer(forKey: Preference.reserve)) << 30) > model.freeSpace {
            notice("There is not enough free space for this file.", detail: nil)
        }
        if session.file?.supportsRange == false { notice("This server cannot resume downloads. If the transfer is interrupted, it starts again.", detail: nil) }
    }

    private func notice(_ text: LocalizedStringKey, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) { Label(text, systemImage: "exclamationmark.circle").font(.subheadline.weight(.medium)); if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) } }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14).card()
    }

    private var fileFacts: some View {
        let release = session.release
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .topLeading)], alignment: .leading, spacing: 18) {
            value("Size", session.file?.size.map(Format.bytes), loading: session.phase == .working)
            value("Resolution", [release.resolution, release.hdr].compactMap { $0 }.joined(separator: " "))
            value("Video", release.videoCodec)
            value("Audio", release.audio)
            value("Languages", release.languages.isEmpty ? nil : release.languages.map(Format.language).joined(separator: ", "))
            value("Source", session.link.map { Redactor.displayHost($0.url) })
            value("Free on this device", Format.bytes(model.freeSpace))
        }
    }

    @ViewBuilder private func value(_ label: LocalizedStringKey, _ text: String?, loading: Bool = false) -> some View {
        if loading || text?.isEmpty == false {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: text ?? "00.00 GB").font(.subheadline.weight(.medium)).redacted(reason: text == nil ? .placeholder : [])
            }
        }
    }

    // MARK: Actions

    @ViewBuilder private var footer: some View {
        VStack(spacing: 12) {
            if session.replacing != nil {
                Button { _ = session.save(download: true) } label: { Text("Replace and Download") }.buttonStyle(PrimaryButton(wide: true)).disabled(session.phase != .ready)
                Button { _ = session.save(download: false) } label: { Text("Replace Source") }.buttonStyle(QuietButton(wide: true)).disabled(!session.canSave)
            } else { switch session.duplicate {
            case .sameFile(let versionID): existing(versionID)
            case .sameItem(let playableID): sameItem(playableID)
            case .none:
                Button { _ = session.save(download: true) } label: { if session.phase == .working { ProgressView().tint(Color(uiColor: .systemBackground)) } else { Text("Download Now") } }
                    .buttonStyle(PrimaryButton(wide: true)).disabled(session.phase != .ready).keyboardShortcut(.defaultAction).accessibilityIdentifier("downloadNow")
                Button { _ = session.save(download: false) } label: { Text("Add to Library") }.buttonStyle(QuietButton(wide: true)).disabled(!session.canSave).accessibilityIdentifier("addToLibrary")
            } }
            Button("Cancel", role: .cancel) { dismiss() }.font(.headline).frame(minHeight: 40).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: 460)
        .padding(.horizontal, 26).padding(.top, 14).padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.background)
    }

    @ViewBuilder private func existing(_ versionID: String) -> some View {
        let version = model.snapshot.locate(versionID: versionID)?.version
        Label(version?.file != nil ? "Already in your library and on this device" : "Already in your library", systemImage: "checkmark.circle").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        if version?.file == nil { Button { model.download([versionID]); dismiss() } label: { Text("Download Existing Item") }.buttonStyle(PrimaryButton(wide: true)) }
        Button { _ = session.save(replacing: versionID, download: false) } label: { Text("Replace Source") }.buttonStyle(QuietButton(wide: true)).disabled(!session.canSave)
    }

    @ViewBuilder private func sameItem(_ playableID: String) -> some View {
        let playable = model.snapshot.locate(playableID: playableID)?.playable
        Label("You already have this title in another version", systemImage: "square.on.square").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        Button { _ = session.save(download: true) } label: { Text("Add as New Version and Download") }.buttonStyle(PrimaryButton(wide: true)).disabled(session.phase != .ready)
        HStack(spacing: 12) {
            if let id = playable?.preferred?.id {
                if playable?.isDownloaded == false { Button { model.download([id]); dismiss() } label: { Text("Download Existing").lineLimit(1).minimumScaleFactor(0.8) }.buttonStyle(QuietButton(wide: true)) }
                Button { _ = session.save(replacing: id, download: false) } label: { Text("Replace Source").lineLimit(1).minimumScaleFactor(0.8) }.buttonStyle(QuietButton(wide: true)).disabled(!session.canSave)
            }
        }
    }

    // MARK: Other states

    private func chooser(_ choices: [FileChoice]) -> some View {
        NavigationStack {
            List(choices) { choice in
                Button { Task { await session.choose(choice) } } label: {
                    HStack { Text(verbatim: choice.name).lineLimit(2); Spacer(); Text(Format.bytes(choice.size)).foregroundStyle(.secondary).monospacedDigit() }
                }
                .foregroundStyle(.primary)
            }
            .navigationTitle("Which file?").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    @ViewBuilder private func rejection(_ kind: LinkKind?) -> some View {
        switch kind {
        case .stremioPage: message(symbol: "film", title: Text("This is a title page, not a video"), detail: Text("In Stremio, open the list of streams, hold one, choose Copy Stream Link, and share that instead."))
        case .stremioLocalServer: message(symbol: "dot.radiowaves.left.and.right", title: Text("This stream only exists inside Stremio"), detail: Text("It is a torrent played by Stremio itself. Choose a stream from your debrid service instead."))
        case .magnet: message(symbol: "link", title: Text("Torrent links are not supported"), detail: Text("Reel downloads video files. Choose Copy Stream Link in Stremio, not Copy Magnet Link."))
        case .playlist: message(symbol: "list.and.film", title: Text("This is a live stream"), detail: Text("Streaming playlists cannot be saved as one file. Choose a source that offers a video file."))
        default: message(symbol: "questionmark.circle", title: Text("No video link found"), detail: Text("Reel needs a secure web address that starts with https."))
        }
    }

    private func message(symbol: String, title: Text, detail: Text) -> some View {
        VStack(spacing: 18) {
            Image(systemName: symbol).font(.system(size: 46, weight: .light)).foregroundStyle(.secondary)
            title.font(.title2.weight(.semibold)).multilineTextAlignment(.center)
            detail.foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Close") { dismiss() }.buttonStyle(PrimaryButton()).padding(.top, 8).accessibilityIdentifier("closeImport")
        }
        .frame(maxWidth: 420).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Finds the right film or show by hand, or keeps a title without any lookup.
struct MatchEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initial: MediaTitle
    var playable: Playable?
    var season: Int?
    var episode: Int?
    let done: (MediaTitle, Int?, Int?) -> Void

    @State private var query = ""
    @State private var kind = TitleKind.movie
    @State private var seasonNumber = 1
    @State private var episodeNumber = 1
    @State private var results: [MetadataCandidate] = []
    @State private var state = SearchState.idle
    @State private var loading: String?

    private enum SearchState { case idle, searching, done, failed }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Type", selection: $kind) { Text("Movie").tag(TitleKind.movie); Text("TV Series").tag(TitleKind.show) }.pickerStyle(.segmented)
                    TextField("Title", text: $query).submitLabel(.search).autocorrectionDisabled()
                    if kind == .show {
                        Stepper("Season \(seasonNumber)", value: $seasonNumber, in: 0...99)
                        Stepper("Episode \(episodeNumber)", value: $episodeNumber, in: 0...9999)
                    }
                }
                Section {
                    switch state {
                    case .searching: HStack { Spacer(); ProgressView(); Spacer() }
                    case .failed: Text("The search service cannot be reached.").foregroundStyle(.secondary)
                    case .done where results.isEmpty: Text("No matches. Try the original title.").foregroundStyle(.secondary)
                    default: ForEach(results) { row($0) }
                    }
                }
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section { Button("Use “\(query)” without details") { finish(MediaTitle(kind: kind, title: query.trimmingCharacters(in: .whitespaces), year: initial.year)) } }
                }
            }
            .navigationTitle("Find Title").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: "\(query)|\(kind.rawValue)") { await search() }
        }
        .onAppear {
            query = initial.originalTitle ?? initial.title
            kind = initial.kind
            seasonNumber = playable?.season ?? season ?? 1
            episodeNumber = playable?.episode ?? episode ?? 1
        }
    }

    private func row(_ candidate: MetadataCandidate) -> some View {
        Button { Task { await choose(candidate) } } label: {
            HStack(spacing: 14) {
                Artwork(address: candidate.posterURL, width: 60).frame(width: 50, height: 75).background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: candidate.title).font(.headline)
                    if let year = candidate.year { Text(verbatim: String(year)).font(.subheadline).foregroundStyle(.secondary) }
                    if let overview = candidate.overview { Text(verbatim: overview).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer()
                if loading == candidate.id { ProgressView() }
            }
        }
        .foregroundStyle(.primary).disabled(loading != nil)
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count > 1 else { results = []; state = .idle; return }
        state = .searching
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        do { results = try await model.metadata.search(text, year: nil, kind: kind); state = .done } catch { if !Task.isCancelled { results = []; state = .failed } }
    }

    private func choose(_ candidate: MetadataCandidate) async {
        loading = candidate.id
        defer { loading = nil }
        guard let title = try? await model.metadata.details(candidate) else { state = .failed; return }
        finish(title)
    }

    private func finish(_ title: MediaTitle) {
        done(title, kind == .show ? seasonNumber : nil, kind == .show ? episodeNumber : nil)
        dismiss()
    }
}
