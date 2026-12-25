import ReelCore
import SwiftUI

enum EmptyKind {
    case movies, shows, watchLater, favorites, collection
    var symbol: String { switch self { case .movies: "film"; case .shows: "tv"; case .watchLater: "clock"; case .favorites: "heart"; case .collection: "rectangle.stack" } }
    var title: LocalizedStringKey { switch self { case .movies: "No movies yet"; case .shows: "No series yet"; case .watchLater: "Nothing to watch later"; case .favorites: "No favorites yet"; case .collection: "This collection is empty" } }
    var hint: LocalizedStringKey {
        switch self {
        case .movies, .shows: "Share a link from Stremio and choose Add to Reel."
        case .watchLater: "Press the clock on a title to keep it here."
        case .favorites: "Press the heart on a title to keep it here."
        case .collection: "Drag posters onto it in the sidebar, or use Select in any list."
        }
    }
}

struct LibraryGrid: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let title: String
    let items: [LibraryEntry]
    var kind: TitleKind?
    let empty: EmptyKind
    /// Enables custom order and removal from this collection.
    var collectionID: String?

    @State private var query = LibraryQuery()
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var removing = false

    private var visible: [LibraryEntry] {
        var query = query
        query.kind = kind
        return query.apply(to: items)
    }

    private var scope: [LibraryEntry] { items.filter { kind == nil || $0.title.kind == kind } }

    var body: some View {
        let visible = visible
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .compact ? 104 : 148), spacing: sizeClass == .compact ? 14 : 22, alignment: .top)], spacing: sizeClass == .compact ? 20 : 28) {
                ForEach(visible) { cell($0, in: visible) }
            }
            .padding(.horizontal, Theme.margin(sizeClass)).padding(.top, 12).padding(.bottom, 60)
            .animation(.snappy(duration: 0.25), value: visible.map(\.id))
        }
        .overlay { if visible.isEmpty { placeholder } }
        .navigationTitle(Text(LocalizedStringKey(title)))
        .searchable(text: $query.search, prompt: "Titles, people, genres")
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom) { if selecting { selectionBar } }
        .onAppear { if collectionID != nil { query.sort = .custom; query.ascending = true } }
        .confirmationDialog("Remove \(selection.count) titles from your library?", isPresented: $removing, titleVisibility: .visible) {
            RemovalChoices(items: scope.filter { selection.contains($0.id) }) { endSelection() }
        }
    }

    @ViewBuilder private func cell(_ item: LibraryEntry, in visible: [LibraryEntry]) -> some View {
        if selecting {
            Button { if selection.remove(item.id) == nil { selection.insert(item.id) } } label: {
                PosterCard(item: item, width: 180)
                    .opacity(selection.contains(item.id) ? 1 : 0.6)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle").font(.title2).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, selection.contains(item.id) ? Theme.accent : .black.opacity(0.4)).padding(8)
                    }
            }
            .buttonStyle(.plain).accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
        } else {
            NavigationLink(value: item.id) { PosterCard(item: item, width: 180) }
                .buttonStyle(.plain)
                .draggable(item.id)
                .dropDestination(for: String.self) { ids, _ in reorder(ids.first, before: item.id, in: visible) }
                .contextMenu { TitleMenu(item: item, collectionID: collectionID) }
                .accessibilityIdentifier("poster-\(item.title.displayTitle)")
        }
    }

    private func reorder(_ moved: String?, before target: String, in visible: [LibraryEntry]) -> Bool {
        guard let collectionID, query.sort == .custom, let moved, moved != target, let collection = model.snapshot.collections.first(where: { $0.id == collectionID }), collection.titleIDs.contains(moved) else { return false }
        var ids = collection.titleIDs
        let forward = (ids.firstIndex(of: moved) ?? 0) < (ids.firstIndex(of: target) ?? 0)
        ids.removeAll { $0 == moved }
        guard let index = ids.firstIndex(of: target) else { return false }
        ids.insert(moved, at: forward ? index + 1 : index)
        model.edit { try $0.reorder(collectionID: collectionID, titleIDs: ids) }
        return true
    }

    @ViewBuilder private var placeholder: some View {
        if scope.isEmpty { ContentUnavailableView(empty.title, systemImage: empty.symbol, description: Text(empty.hint)) } else if !query.search.isEmpty { ContentUnavailableView.search(text: query.search) } else {
            ContentUnavailableView { Label("Nothing matches these filters", systemImage: "line.3.horizontal.decrease") } actions: { Button("Clear Filters") { query.clearFilters() } }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if selecting { Button("Done") { endSelection() }.fontWeight(.semibold) } else {
                filterMenu
                sortMenu
                Button("Select") { selecting = true }.disabled(scope.isEmpty)
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $query.sort) {
                ForEach(LibrarySort.allCases.filter { $0 != .custom || collectionID != nil }, id: \.self) { Text($0.label).tag($0) }
            }
            Divider()
            Picker("Order", selection: $query.ascending) { Text("Ascending").tag(true); Text("Descending").tag(false) }
        } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
    }

    private var filterMenu: some View {
        Menu {
            Section { ForEach([StatusFilter.downloaded, .notDownloaded, .downloading], id: \.self, content: statusToggle) }
            Section { ForEach([StatusFilter.watched, .unwatched], id: \.self, content: statusToggle) }
            Section {
                picker("Genre", $query.genre, Set(scope.flatMap(\.title.genres)).sorted()) { $0 }
                picker("Resolution", $query.resolution, Set(scope.flatMap(\.playables).flatMap(\.versions).compactMap(\.version.resolution)).sorted { $0.localizedStandardCompare($1) == .orderedDescending }) { $0 }
                picker("Language", $query.language, Set(scope.flatMap { item in item.playables.flatMap(\.versions).flatMap(\.version.languages) + [item.title.originalLanguage].compactMap { $0 } }).subtracting(["multi"]).sorted()) { Format.language($0) }
            }
            if query.isFiltered { Button("Clear Filters", role: .destructive) { query.clearFilters() } }
        } label: { Label("Filter", systemImage: query.isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
            .menuActionDismissBehavior(.disabled)
    }

    private func statusToggle(_ status: StatusFilter) -> some View {
        Toggle(status.label, isOn: Binding(get: { query.statuses.contains(status) }, set: { if $0 { query.statuses.insert(status) } else { query.statuses.remove(status) } }))
    }

    @ViewBuilder private func picker(_ title: LocalizedStringKey, _ value: Binding<String?>, _ options: [String], _ label: @escaping (String) -> String) -> some View {
        if !options.isEmpty {
            Picker(title, selection: value) { Text("Any").tag(String?.none); ForEach(options, id: \.self) { Text(verbatim: label($0)).tag(String?.some($0)) } }.pickerStyle(.menu)
        }
    }

    // MARK: Selection

    private var chosen: [LibraryEntry] { scope.filter { selection.contains($0.id) } }

    private func endSelection() { selecting = false; selection = [] }

    private var selectionBar: some View {
        HStack(spacing: 4) {
            Text("\(selection.count) selected").font(.subheadline.weight(.medium)).monospacedDigit().padding(.trailing, 10)
            Menu { CollectionPicker(titleIDs: Array(selection)) { endSelection() } } label: { Label("Add to Collection", systemImage: "rectangle.stack.badge.plus") }
            Button { mark { $0.favorite = true } } label: { Label("Favorite", systemImage: "heart") }
            Button { mark { $0.watchLater = true } } label: { Label("Watch Later", systemImage: "clock") }
            Button { model.edit { try $0.setWatched(true, playableIDs: chosen.flatMap(\.playables).map(\.id)) }; endSelection() } label: { Label("Mark as Watched", systemImage: "checkmark") }
            Button { model.download(chosen.flatMap(\.playables).filter { !$0.isDownloaded }.compactMap { $0.preferred?.id }); endSelection() } label: { Label("Download", systemImage: "arrow.down.circle") }
            Button { model.removeDownloads(chosen.flatMap(\.playables).flatMap(\.versions).filter { $0.file != nil }.map(\.id)); endSelection() } label: { Label("Remove Downloads", systemImage: "arrow.down.circle.dotted") }
                .disabled(!chosen.contains(where: \.isDownloaded))
            if let collectionID { Button { model.edit { try $0.remove(titleIDs: Array(selection), from: collectionID) }; endSelection() } label: { Label("Remove from Collection", systemImage: "rectangle.stack.badge.minus") } }
            Button(role: .destructive) { removing = true } label: { Label("Remove from Library", systemImage: "trash") }.tint(.red)
        }
        .labelStyle(.iconOnly).font(.title3).buttonStyle(SelectionBarButton()).disabled(selection.isEmpty)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 10)
    }

    private func mark(_ change: @escaping (inout MediaTitle) -> Void) {
        model.edit { store in for id in selection { try store.mutateTitle(id, change) } }
        endSelection()
    }
}

private struct SelectionBarButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 44, height: 44).contentShape(.rect).opacity(!isEnabled ? 0.3 : configuration.isPressed ? 0.5 : 1).hoverEffect(.highlight)
    }
}

/// The two ways of removing an entry. What happens to files is always asked.
struct RemovalChoices: View {
    @Environment(AppModel.self) private var model
    let items: [LibraryEntry]
    var done: () -> Void = {}

    var body: some View {
        if items.contains(where: \.isDownloaded) {
            Button("Remove and Delete Files", role: .destructive) { model.removeFromLibrary(titleIDs: items.map(\.id), deleteFiles: true); done() }
            Button("Remove, Keep Files in Files App") { model.removeFromLibrary(titleIDs: items.map(\.id), deleteFiles: false); done() }
        } else { Button("Remove from Library", role: .destructive) { model.removeFromLibrary(titleIDs: items.map(\.id), deleteFiles: true); done() } }
        Button("Cancel", role: .cancel) {}
    }
}

/// Menu content: every collection, plus creating one.
struct CollectionPicker: View {
    @Environment(AppModel.self) private var model
    let titleIDs: [String]
    var done: () -> Void = {}

    var body: some View {
        ForEach(model.snapshot.collections) { item in
            let contained = titleIDs.allSatisfy(item.titleIDs.contains)
            Button {
                model.edit { try contained ? $0.remove(titleIDs: titleIDs, from: item.id) : $0.add(titleIDs: titleIDs, to: item.id) }
                done()
            } label: { Label(item.collection.name, systemImage: contained ? "checkmark" : item.collection.symbol) }
        }
        Button {
            let collection = MediaCollection(name: String(localized: "New Collection"))
            model.edit { try $0.save(collection); try $0.add(titleIDs: titleIDs, to: collection.id) }
            model.show(Toast(text: String(localized: "Added to New Collection. Rename it in Collections."), symbol: "rectangle.stack.badge.plus"))
            done()
        } label: { Label("New Collection", systemImage: "plus") }
    }
}

/// Context menu shared by every poster.
struct TitleMenu: View {
    @Environment(AppModel.self) private var model
    let item: LibraryEntry
    var collectionID: String?

    var body: some View {
        if let next = item.nextUp, next.isDownloaded { Button { model.play(next) } label: { Label("Play", systemImage: "play") } }
        let missing = item.playables.filter { !$0.isDownloaded && $0.preferred?.download == nil }.compactMap { $0.preferred?.id }
        if !missing.isEmpty { Button { model.download(missing) } label: { Label("Download", systemImage: "arrow.down.circle") } }
        Button { model.edit { try $0.mutateTitle(item.id) { $0.favorite.toggle() } } } label: { Label(item.title.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: item.title.favorite ? "heart.slash" : "heart") }
        Button { model.edit { try $0.mutateTitle(item.id) { $0.watchLater.toggle() } } } label: { Label(item.title.watchLater ? "Remove from Watch Later" : "Watch Later", systemImage: "clock") }
        Button { model.edit { try $0.setWatched(!item.isWatched, playableIDs: item.playables.map(\.id)) } } label: { Label(item.isWatched ? "Mark as Unwatched" : "Mark as Watched", systemImage: item.isWatched ? "circle" : "checkmark.circle") }
        Menu { CollectionPicker(titleIDs: [item.id]) } label: { Label("Collections", systemImage: "rectangle.stack") }
        if let collectionID { Button { model.edit { try $0.remove(titleIDs: [item.id], from: collectionID) } } label: { Label("Remove from Collection", systemImage: "rectangle.stack.badge.minus") } }
        if item.isDownloaded {
            Divider()
            Button(role: .destructive) { model.removeDownloads(item.playables.flatMap(\.versions).filter { $0.file != nil }.map(\.id)) } label: { Label("Remove Download", systemImage: "arrow.down.circle.dotted") }
        }
    }
}

extension LibrarySort {
    var label: LocalizedStringKey {
        switch self {
        case .title: "Title"
        case .dateAdded: "Date Added"
        case .releaseYear: "Release Year"
        case .fileSize: "File Size"
        case .runtime: "Runtime"
        case .lastWatched: "Last Watched"
        case .downloadStatus: "Download Status"
        case .custom: "Custom Order"
        }
    }
}

extension StatusFilter {
    var label: LocalizedStringKey {
        switch self {
        case .downloaded: "Downloaded"
        case .notDownloaded: "Not Downloaded"
        case .downloading: "Downloading"
        case .watched: "Watched"
        case .unwatched: "Unwatched"
        }
    }
}
