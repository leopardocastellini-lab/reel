import ReelCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage(Preference.onboarded) private var onboarded = false
    @State private var columns = NavigationSplitViewVisibility.automatic

    var body: some View {
        @Bindable var model = model
        Group {
            if let error = model.startupError {
                ContentUnavailableView {
                    Label("Your library could not be opened", systemImage: "externaldrive.badge.exclamationmark")
                } description: { Text("Nothing was deleted.") + Text(verbatim: "\n\(error)") } actions: { Button("Try Again") { model.start() }.buttonStyle(.borderedProminent) }
            } else if sizeClass == .compact { CompactRoot() } else {
                NavigationSplitView(columnVisibility: $columns) { Sidebar() } detail: { SectionStack(section: model.section ?? .home) }
            }
        }
        .background(Theme.background)
        .overlay(alignment: .bottom) {
            if let toast = model.toast { ToastView(toast: toast).transition(.move(edge: .bottom).combined(with: .opacity)).id(toast.id) }
        }
        .animation(.snappy(duration: 0.3), value: model.toast)
        .sheet(item: $model.importSession) { ImportSheet(session: $0).presentationDetents([.large]).presentationDragIndicator(.hidden) }
        .fullScreenCover(item: $model.player) { PlayerScreen(request: $0) }
        .sheet(isPresented: Binding(get: { !onboarded && model.isLoaded && model.importSession == nil }, set: { if !$0 { onboarded = true } })) { WelcomeView { onboarded = true } }
    }
}

/// One section with its own navigation. Details are pushed on top of it.
struct SectionStack: View {
    @Environment(AppModel.self) private var model
    let section: LibrarySection

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            content
                .background(Theme.background)
                .navigationDestination(for: String.self) { TitleDetail(titleID: $0).background(Theme.background) }
        }
        .id(section)
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .home: HomeView()
        case .movies: LibraryGrid(title: "Movies", items: model.snapshot.items, kind: .movie, empty: .movies)
        case .shows: LibraryGrid(title: "TV Series", items: model.snapshot.items, kind: .show, empty: .shows)
        case .downloads: DownloadsView()
        case .watchLater: LibraryGrid(title: "Watch Later", items: model.snapshot.items.filter(\.title.watchLater), empty: .watchLater)
        case .favorites: LibraryGrid(title: "Favorites", items: model.snapshot.items.filter(\.title.favorite), empty: .favorites)
        case .collections: CollectionsView()
        case .collection(let id): CollectionView(collectionID: id)
        case .settings: SettingsView()
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var creating = false

    var body: some View {
        @Bindable var model = model
        List(selection: $model.section) {
            Section {
                row(.home, "Home", "house")
                row(.movies, "Movies", "film")
                row(.shows, "TV Series", "tv")
                row(.downloads, "Downloads", "arrow.down.circle").badge(activeDownloads)
            }
            Section("Lists") {
                row(.watchLater, "Watch Later", "clock")
                    .dropDestination(for: String.self) { ids, _ in mark(ids) { $0.watchLater = true } }
                row(.favorites, "Favorites", "heart")
                    .dropDestination(for: String.self) { ids, _ in mark(ids) { $0.favorite = true } }
            }
            Section {
                ForEach(model.snapshot.collections) { item in
                    Label(item.collection.name, systemImage: item.collection.symbol)
                        .tag(LibrarySection.collection(item.id))
                        .badge(item.titleIDs.count)
                        .dropDestination(for: String.self) { ids, _ in
                            let known = ids.filter { model.snapshot.item($0) != nil }
                            model.edit { try $0.add(titleIDs: known, to: item.id) }
                            return !known.isEmpty
                        }
                }
                .onMove { source, target in
                    var ids = model.snapshot.collections.map(\.id)
                    ids.move(fromOffsets: source, toOffset: target)
                    model.edit { try $0.reorderCollections(ids) }
                }
                Button { creating = true } label: { Label("New Collection", systemImage: "plus") }.foregroundStyle(.secondary)
            } header: { Text("Collections") }
            Section { row(.settings, "Settings", "gearshape") }
        }
        .navigationTitle("Reel")
        .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
        .sheet(isPresented: $creating) { CollectionEditor(collection: nil) }
    }

    private var activeDownloads: Int { model.snapshot.items.flatMap(\.playables).flatMap(\.versions).filter { $0.download != nil }.count }

    private func row(_ section: LibrarySection, _ title: LocalizedStringKey, _ symbol: String) -> some View { Label(title, systemImage: symbol).tag(section) }

    private func mark(_ ids: [String], _ change: @escaping (inout MediaTitle) -> Void) -> Bool {
        let known = ids.filter { model.snapshot.item($0) != nil }
        model.edit { store in for id in known { try store.mutateTitle(id, change) } }
        return !known.isEmpty
    }
}

/// iPhone and narrow Split View.
struct CompactRoot: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView(selection: Binding(get: { tab }, set: { model.section = $0 })) {
            SectionStack(section: tab == .home ? model.section ?? .home : .home).tabItem { Label("Home", systemImage: "house") }.tag(LibrarySection.home)
            SectionStack(section: .movies).tabItem { Label("Movies", systemImage: "film") }.tag(LibrarySection.movies)
            SectionStack(section: .shows).tabItem { Label("TV Series", systemImage: "tv") }.tag(LibrarySection.shows)
            SectionStack(section: .downloads).tabItem { Label("Downloads", systemImage: "arrow.down.circle") }.tag(LibrarySection.downloads)
            CompactMore().tabItem { Label("More", systemImage: "ellipsis") }.tag(LibrarySection.settings)
        }
    }

    private var tab: LibrarySection {
        switch model.section ?? .home {
        case .movies, .shows, .downloads, .home: return model.section ?? .home
        default: return .settings
        }
    }
}

private struct CompactMore: View {
    @Environment(AppModel.self) private var model
    @State private var route: [LibrarySection] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    link(.watchLater, "Watch Later", "clock")
                    link(.favorites, "Favorites", "heart")
                    link(.collections, "Collections", "rectangle.stack")
                }
                Section { NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") } }
            }
            .navigationTitle("More")
        }
    }

    private func link(_ section: LibrarySection, _ title: LocalizedStringKey, _ symbol: String) -> some View {
        NavigationLink { CompactSection(section: section) } label: { Label(title, systemImage: symbol) }
    }
}

private struct CompactSection: View {
    @Environment(AppModel.self) private var model
    let section: LibrarySection
    var body: some View {
        Group {
            switch section {
            case .watchLater: LibraryGrid(title: "Watch Later", items: model.snapshot.items.filter(\.title.watchLater), empty: .watchLater)
            case .favorites: LibraryGrid(title: "Favorites", items: model.snapshot.items.filter(\.title.favorite), empty: .favorites)
            default: CollectionsView()
            }
        }
        .navigationDestination(for: String.self) { TitleDetail(titleID: $0) }
    }
}

/// Adds a link without the share sheet.
struct AddLinkButton: View {
    @Environment(AppModel.self) private var model
    @State private var typing = false
    @State private var text = ""

    var body: some View {
        Button { typing = true } label: { Label("Add Link", systemImage: "plus") }
            .keyboardShortcut("n")
            .popover(isPresented: $typing) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Add a video link").font(.headline)
                    TextField("https://", text: $text).textFieldStyle(.roundedBorder).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(submit)
                        .accessibilityIdentifier("linkField")
                    HStack {
                        // The system paste button needs no permission prompt.
                        PasteButton(payloadType: String.self) { items in text = items.first ?? ""; Task { @MainActor in submit() } }.buttonBorderShape(.capsule)
                        Spacer()
                        Button("Continue", action: submit).buttonStyle(.borderedProminent).disabled(text.isEmpty).accessibilityIdentifier("linkContinue")
                    }
                }
                .padding(20).frame(minWidth: 340).presentationCompactAdaptation(.popover)
            }
    }

    private func submit() {
        let link = text
        guard !link.isEmpty else { return }
        typing = false
        text = "" // Links are credentials and should not linger on screen.
        Task { try? await Task.sleep(for: .milliseconds(350)); model.beginImport(text: link) }
    }
}
