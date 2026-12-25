import ReelCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var items: [LibraryEntry] { model.snapshot.items }

    /// Films in progress, and shows whose next episode is waiting.
    private var continuing: [(LibraryEntry, PlayableItem)] {
        items.compactMap { item -> (LibraryEntry, PlayableItem, Date)? in
            guard let last = item.lastPlayedAt, let next = item.nextUp, !next.playable.watched, next.isDownloaded else { return nil }
            guard next.playable.isInProgress || item.title.kind == .show else { return nil }
            return (item, next, last)
        }
        .sorted { $0.2 > $1.2 }.prefix(12).map { ($0.0, $0.1) }
    }

    /// The large header needs a wide picture, so titles that have one go first.
    private var featured: LibraryEntry? {
        if let current = continuing.first?.0 { return current }
        let candidates = recentlyDownloaded + recentlyAdded
        return candidates.first { $0.title.backdropURL != nil } ?? candidates.first
    }
    private var recentlyAdded: [LibraryEntry] { Array(items.sorted { $0.lastAddedAt > $1.lastAddedAt }.prefix(18)) }
    private var offline: [LibraryEntry] { items.filter(\.isDownloaded).sorted { TitleNormalizer.sortKey($0.title.displayTitle) < TitleNormalizer.sortKey($1.title.displayTitle) } }
    private var recentlyDownloaded: [LibraryEntry] { Array(items.filter(\.isDownloaded).sorted { ($0.lastDownloadedAt ?? .distantPast) > ($1.lastDownloadedAt ?? .distantPast) }.prefix(18)) }

    var body: some View {
        Group {
            if items.isEmpty { EmptyLibrary() } else { shelves }
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { AddLinkButton() } }
        .navigationTitle(items.isEmpty ? "Home" : "")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var shelves: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                if let featured { Hero(item: featured) }
                if !continuing.isEmpty {
                    Shelf("Continue Watching") {
                        ForEach(continuing, id: \.1.id) { item, playable in ContinueCard(item: item, playable: playable).frame(width: sizeClass == .compact ? 250 : 300) }
                    }
                }
                posters("Available Offline", offline)
                posters("Recently Added", recentlyAdded)
                if recentlyDownloaded.count > 1 { posters("Recently Downloaded", recentlyDownloaded) }
                let collections = model.snapshot.collections.filter { !$0.titleIDs.isEmpty }
                if !collections.isEmpty {
                    Shelf("My Collections") { ForEach(collections) { CollectionCard(item: $0).frame(width: 230) } }
                }
            }
            .padding(.bottom, 50)
        }
        .ignoresSafeArea(edges: .top)
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private func posters(_ title: LocalizedStringKey, _ items: [LibraryEntry]) -> some View {
        if !items.isEmpty {
            Shelf(title) {
                ForEach(items) { item in
                    NavigationLink(value: item.id) { PosterCard(item: item, width: sizeClass == .compact ? 120 : 156).frame(width: sizeClass == .compact ? 120 : 156) }
                        .buttonStyle(.plain).draggable(item.id).contextMenu { TitleMenu(item: item) }
                }
            }
        }
    }
}

struct Shelf<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let title: LocalizedStringKey
    let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold)).padding(.horizontal, Theme.margin(sizeClass)).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 18) { content }.scrollTargetLayout().padding(.vertical, 4)
            }
            .contentMargins(.horizontal, Theme.margin(sizeClass), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }
}

private struct Hero: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let item: LibraryEntry

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Backdrop(title: item.title, height: sizeClass == .compact ? 400 : 500)
            VStack(alignment: .leading, spacing: 12) {
                Text(item.title.displayTitle)
                    .font(.system(size: sizeClass == .compact ? 32 : 50, weight: .bold, design: .serif)).lineLimit(2).minimumScaleFactor(0.6)
                Text(item.facts).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if sizeClass != .compact, let overview = item.title.overview { Text(overview).font(.body).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: 560, alignment: .leading) }
                HStack(spacing: 12) {
                    if let next = item.nextUp { MainAction(item: item, playable: next) }
                    NavigationLink(value: item.id) { Text("Details") }.buttonStyle(QuietButton())
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, Theme.margin(sizeClass))
        }
    }
}

/// Wide artwork that melts into the page behind the text.
struct Backdrop: View {
    let title: MediaTitle
    let height: CGFloat

    var body: some View {
        let address = title.backdropURL ?? title.posterAddress
        Artwork(address: address, width: 1100)
            .frame(maxWidth: .infinity).frame(height: address == nil ? height * 0.75 : height)
            .background(Theme.surface)
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.15), .init(color: Theme.background.opacity(0.55), location: 0.48), .init(color: Theme.background.opacity(0.93), location: 0.76), .init(color: Theme.background, location: 1)], startPoint: .top, endPoint: .bottom)
            }
    }
}

struct ContinueCard: View {
    @Environment(AppModel.self) private var model
    let item: LibraryEntry
    let playable: PlayableItem

    var body: some View {
        Button { model.play(playable) } label: {
            VStack(alignment: .leading, spacing: 9) {
                Artwork(address: playable.playable.stillURL ?? item.title.backdropURL ?? item.title.posterAddress, width: 320)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(Theme.surface)
                    .overlay(alignment: .bottom) { if playable.playable.progress > 0 { ProgressLine(fraction: playable.playable.progress).padding(10) } }
                    .overlay { Image(systemName: "play.fill").font(.title3).foregroundStyle(.white).padding(14).background(.black.opacity(0.55), in: Circle()) }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title.displayTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).hoverEffect(.lift)
        .contextMenu { TitleMenu(item: item) }
    }

    private var detail: String {
        var parts: [String] = []
        if let code = playable.playable.episodeCode { parts.append(code) }
        if playable.playable.isInProgress { parts.append(String(localized: "\(Format.remaining(playable.playable.duration - playable.playable.position)) left")) } else if let name = playable.playable.name { parts.append(name) }
        return parts.joined(separator: " · ")
    }
}

/// Shown once, when there is nothing to show yet: how to add the first film.
struct EmptyLibrary: View {
    var body: some View {
        VStack(spacing: 26) {
            Image(systemName: "film.stack").font(.system(size: 52, weight: .light)).foregroundStyle(.secondary)
            VStack(spacing: 8) {
                Text("Your library is empty").font(.title2.weight(.semibold))
                Text("In Stremio, share a stream or copy its link, then choose Add to Reel. You can also paste a link here.").foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            AddLinkButton().labelStyle(.titleAndIcon).buttonStyle(PrimaryButton())
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
