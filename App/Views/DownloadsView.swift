import ReelCore
import SwiftUI

struct DownloadsView: View {
    @Environment(AppModel.self) private var model

    private struct Entry: Identifiable {
        let item: LibraryEntry, playable: PlayableItem, version: VersionItem
        var id: String { version.id }
    }

    private var entries: [Entry] { model.snapshot.items.flatMap { item in item.playables.flatMap { playable in playable.versions.map { Entry(item: item, playable: playable, version: $0) } } } }

    var body: some View {
        let entries = entries
        let pending = entries.filter { $0.version.download != nil }.sorted { ($0.version.download?.position ?? 0) < ($1.version.download?.position ?? 0) }
        let active = pending.filter { [.downloading, .resolving].contains($0.version.status) }
        let waiting = pending.filter { [.queued, .paused].contains($0.version.status) }
        let troubled = pending.filter { [.failed, .sourceExpired].contains($0.version.status) }
        let done = entries.filter { $0.version.file != nil }.sorted { ($0.version.file?.downloadedAt ?? .distantPast) > ($1.version.file?.downloadedAt ?? .distantPast) }
        List {
            section("Downloading", active)
            section("Waiting", waiting)
            section("Needs Attention", troubled)
            if !done.isEmpty {
                Section("On This Device") {
                    ForEach(done) { entry in row(entry).swipeActions { Button(role: .destructive) { model.removeDownloads([entry.id]) } label: { Label("Remove Download", systemImage: "trash") } } }
                }
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden)
        .overlay { if pending.isEmpty && done.isEmpty { ContentUnavailableView("No downloads", systemImage: "arrow.down.circle", description: Text("Films you download are stored on this device and play without internet.")) } }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !active.isEmpty || waiting.contains(where: { $0.version.status == .queued }) { Button { model.pauseAll() } label: { Label("Pause All", systemImage: "pause") } }
                if pending.contains(where: { [.paused, .failed].contains($0.version.status) }) { Button { model.resumeAll() } label: { Label("Resume All", systemImage: "play") } }
                NavigationLink { StorageView() } label: { Label("Storage", systemImage: "internaldrive") }
            }
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ entries: [Entry]) -> some View {
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries) { entry in
                    row(entry)
                        .swipeActions { Button(role: .destructive) { model.cancel(entry.id) } label: { Label("Cancel", systemImage: "xmark") } }
                        .contextMenu {
                            if entry.version.status == .queued { Button { model.moveToFront(entry.id) } label: { Label("Download Next", systemImage: "arrow.up.to.line") } }
                            Button(role: .destructive) { model.cancel(entry.id) } label: { Label("Cancel Download", systemImage: "xmark") }
                        }
                }
            }
        }
    }

    private func row(_ entry: Entry) -> some View {
        HStack(spacing: 16) {
            NavigationLink(value: entry.item.id) {
                HStack(spacing: 16) {
                    Poster(title: entry.item.title, width: 60).frame(width: 46)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: [entry.item.title.displayTitle, entry.playable.playable.episodeCode].compactMap { $0 }.joined(separator: "  ")).font(.headline).lineLimit(1)
                        DownloadDetail(version: entry.version)
                    }
                }
            }
            if entry.version.file == nil { DownloadControl(version: entry.version) }
        }
        .listRowBackground(Theme.surface)
    }
}

/// Second line of a download row: amounts, speed and time, or what went wrong.
private struct DownloadDetail: View {
    @Environment(AppModel.self) private var model
    let version: VersionItem

    var body: some View {
        switch version.status {
        case .downloaded: caption([version.version.qualityLabel, version.file.map { Format.bytes($0.size) } ?? ""])
        case .downloading, .paused:
            let plan = version.download?.plan
            let live = model.progress[version.id]
            let received = live?.received ?? plan?.completedBytes ?? 0
            let total = live?.total ?? plan?.total ?? 0
            VStack(alignment: .leading, spacing: 6) {
                ProgressLine(fraction: total > 0 ? Double(received) / Double(total) : 0)
                if version.status == .paused { caption([String(localized: "Paused"), "\(Format.bytes(received)) / \(Format.bytes(total))"]) } else {
                    caption([(total > 0 ? Double(received) / Double(total) : 0).formatted(.percent.precision(.fractionLength(0))), "\(Format.bytes(received)) / \(Format.bytes(total))",
                             live.map { $0.bytesPerSecond > 0 ? Format.speed($0.bytesPerSecond) : "" } ?? "", live?.secondsRemaining.map { String(localized: "\(Format.remaining($0)) left") } ?? ""])
                }
                if plan?.supportsRange == false { Text("This server cannot resume. Pausing starts over.").font(.caption2).foregroundStyle(.tertiary) }
            }
        case .resolving: caption([String(localized: "Preparing link")])
        case .queued: caption([String(localized: "Waiting"), version.version.size.map(Format.bytes) ?? ""])
        case .failed, .sourceExpired:
            if let issue = version.download?.issue { IssueText(issue: issue); Text(issue.explanation).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
        case .saved: EmptyView()
        }
    }

    private func caption(_ parts: [String]) -> some View { Text(verbatim: parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
}

struct StorageView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preference.reserve) private var reserve = 2
    @State private var usage: StorageUsage?
    @State private var selection = Set<String>()
    @State private var confirming: Confirmation?
    @State private var editMode = EditMode.inactive

    private enum Confirmation: Identifiable { case watched, temporary; var id: Self { self } }

    private struct StoredFile: Identifiable {
        let id: String, name: String, title: MediaTitle, size: Int64, watched: Bool
    }

    private var files: [StoredFile] {
        var found: [StoredFile] = []
        for item in model.snapshot.items {
            for playable in item.playables {
                let name = [item.title.displayTitle, playable.playable.episodeCode].compactMap { $0 }.joined(separator: "  ")
                for version in playable.versions {
                    guard let file = version.file else { continue }
                    found.append(StoredFile(id: version.id, name: name, title: item.title, size: file.size, watched: playable.playable.watched))
                }
            }
        }
        return found.sorted { $0.size > $1.size }
    }

    var body: some View {
        let files = files
        List(selection: $selection) {
            Section { overview.padding(.vertical, 8) }.listRowBackground(Theme.surface)
            Section {
                Stepper(value: $reserve, in: 0...50) { LabeledContent("Always keep free", value: Format.bytes(Int64(reserve) << 30)) }
                    .onChange(of: reserve) { model.applyDownloadSettings() }
                Button("Remove Watched Downloads") { confirming = .watched }.disabled(!files.contains(where: \.watched))
                Button("Clear Unfinished Downloads") { confirming = .temporary }.disabled((usage?.temporary ?? 0) == 0)
                Button("Clear Artwork Cache") { ArtworkStore.shared.clear(); Task { await refresh() } }.disabled((usage?.artwork ?? 0) == 0)
            } footer: { Text("Clearing never removes titles from your library, and nothing is deleted from Real-Debrid.") }
                .listRowBackground(Theme.surface)
            if !files.isEmpty {
                Section("Largest Downloads") {
                    ForEach(files) { file in
                        HStack(spacing: 14) {
                            Poster(title: file.title, width: 50).frame(width: 36)
                            VStack(alignment: .leading, spacing: 2) { Text(verbatim: file.name).lineLimit(1); if file.watched { Text("Watched").font(.caption).foregroundStyle(.secondary) } }
                            Spacer()
                            Text(Format.bytes(file.size)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .swipeActions { Button(role: .destructive) { remove([file.id]) } label: { Label("Remove Download", systemImage: "trash") } }
                    }
                }
                .listRowBackground(Theme.surface)
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Theme.background)
        .environment(\.editMode, $editMode)
        .navigationTitle("Storage")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if editMode == .active, !selection.isEmpty { Button("Remove \(selection.count)", role: .destructive) { remove(Array(selection)); selection = []; editMode = .inactive } }
                if !files.isEmpty { Button(editMode == .active ? "Done" : "Select") { withAnimation { editMode = editMode == .active ? .inactive : .active; selection = [] } } }
            }
        }
        .task(id: model.snapshot) { await refresh() }
        .confirmationDialog("Are you sure?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible, presenting: confirming) { which in
            switch which {
            case .watched: Button("Remove Watched Downloads", role: .destructive) { remove(files.filter(\.watched).map(\.id)) }
            case .temporary: Button("Cancel and Clear", role: .destructive) { Task { await model.clearTemporaryFiles(); await refresh() } }
            }
        } message: { which in
            switch which {
            case .watched: Text("The files are deleted. The titles stay in your library.")
            case .temporary: Text("Unfinished and paused downloads are cancelled and their data is deleted. The titles stay in your library.")
            }
        }
    }

    private func refresh() async { usage = await model.storageUsage() }
    private func remove(_ ids: [String]) { model.removeDownloads(ids); Task { await refresh() } }

    private var overview: some View {
        let usage = usage ?? StorageUsage()
        let other = max(0, usage.total - usage.free - usage.reel)
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.bytes(usage.free)).font(.system(.largeTitle, design: .serif, weight: .bold))
                Text("free of \(Format.bytes(usage.total))").foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach([(usage.videos, Theme.accent), (usage.artwork + usage.temporary, Theme.accent.opacity(0.45)), (other, Color.primary.opacity(0.22))], id: \.1) { size, color in
                        if size > 0, usage.total > 0 { Rectangle().fill(color).frame(width: max(2, proxy.size.width * Double(size) / Double(usage.total))) }
                    }
                    Rectangle().fill(Color.primary.opacity(0.07))
                }
            }
            .frame(height: 12).clipShape(Capsule()).accessibilityHidden(true)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                line("Downloaded videos", usage.videos, Theme.accent)
                line("Artwork", usage.artwork, Theme.accent.opacity(0.45))
                line("Unfinished downloads", usage.temporary, Theme.accent.opacity(0.45))
                line("Other apps and iPadOS", other, Color.primary.opacity(0.22))
            }
        }
        .redacted(reason: self.usage == nil ? .placeholder : [])
    }

    private func line(_ label: LocalizedStringKey, _ size: Int64, _ color: Color) -> some View {
        GridRow { HStack(spacing: 10) { Circle().fill(color).frame(width: 9, height: 9); Text(label) }; Text(Format.bytes(size)).foregroundStyle(.secondary).monospacedDigit().gridColumnAlignment(.trailing) }.font(.subheadline)
    }
}
