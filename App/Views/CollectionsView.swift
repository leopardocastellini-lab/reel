import ReelCore
import SwiftUI

struct CollectionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var creating = false

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 22)], spacing: 26) { ForEach(model.snapshot.collections) { CollectionCard(item: $0) } }
                .padding(Theme.margin(sizeClass))
        }
        .overlay { if model.snapshot.collections.isEmpty { ContentUnavailableView("No collections yet", systemImage: "rectangle.stack", description: Text("Group titles for a trip, a mood or a person.")) } }
        .navigationTitle("Collections")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { creating = true } label: { Label("New Collection", systemImage: "plus") } } }
        .sheet(isPresented: $creating) { CollectionEditor(collection: nil) }
    }
}

/// Fanned posters of the first titles inside.
struct CollectionCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let item: CollectionItem

    var body: some View {
        Group {
            if sizeClass == .compact { NavigationLink { CollectionView(collectionID: item.id) } label: { label } } else { Button { model.section = .collection(item.id) } label: { label } }
        }
        .buttonStyle(.plain).hoverEffect(.lift)
    }

    private var label: some View {
        let titles = item.titleIDs.prefix(3).compactMap { model.snapshot.item($0)?.title }
        return VStack(alignment: .leading, spacing: 10) {
            ZStack {
                Rectangle().fill(Theme.surface)
                if titles.isEmpty { Image(systemName: item.collection.symbol).font(.largeTitle).foregroundStyle(.secondary) }
                ForEach(Array(titles.enumerated()).reversed(), id: \.element.id) { index, title in
                    Poster(title: title, width: 110).frame(width: 78).rotationEffect(.degrees(Double(index) * 7 - 5)).offset(x: CGFloat(index) * 42 - CGFloat(titles.count - 1) * 21, y: CGFloat(index) * 3)
                }
            }
            .aspectRatio(1.6, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            Text(verbatim: item.collection.name).font(.subheadline.weight(.medium)).lineLimit(1)
            Text("\(item.titleIDs.count) titles").font(.caption).foregroundStyle(.secondary).padding(.top, -6)
        }
        .contentShape(.rect)
    }
}

struct CollectionView: View {
    @Environment(AppModel.self) private var model
    let collectionID: String
    @State private var editing = false
    @State private var deleting = false

    var body: some View {
        if let item = model.snapshot.collections.first(where: { $0.id == collectionID }) {
            LibraryGrid(title: item.collection.name, items: item.titleIDs.compactMap { model.snapshot.item($0) }, empty: .collection, collectionID: collectionID)
                .toolbar {
                    ToolbarItem(placement: .secondaryAction) { Button { editing = true } label: { Label("Edit Collection", systemImage: "pencil") } }
                    ToolbarItem(placement: .secondaryAction) { Button(role: .destructive) { deleting = true } label: { Label("Delete Collection", systemImage: "trash") } }
                }
                .sheet(isPresented: $editing) { CollectionEditor(collection: item.collection) }
                .confirmationDialog("Delete “\(item.collection.name)”?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete Collection", role: .destructive) { model.section = .home; model.edit { try $0.removeCollection(collectionID) } }
                } message: { Text("The titles inside stay in your library.") }
        } else { ContentUnavailableView("Collection not found", systemImage: "rectangle.stack") }
    }
}

struct CollectionEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let collection: MediaCollection?
    @State private var name = ""
    @State private var symbol = "rectangle.stack"

    private static let symbols = ["rectangle.stack", "heart", "airplane", "suitcase", "graduationcap", "gift", "snowflake", "sparkles", "moon.stars", "theatermasks", "magnifyingglass", "bolt", "figure.2", "popcorn", "globe.europe.africa", "music.note"]

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Section("Symbol") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], spacing: 10) {
                        ForEach(Self.symbols, id: \.self) { name in
                            Button { symbol = name } label: { Image(systemName: name).font(.title3).frame(width: 46, height: 46).background(symbol == name ? Theme.accent.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous)) }
                                .buttonStyle(.plain).accessibilityAddTraits(symbol == name ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle(collection == nil ? "New Collection" : "Edit Collection").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
        }
        .onAppear { if let collection { name = collection.name; symbol = collection.symbol } }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        var edited = collection ?? MediaCollection(name: "")
        if collection == nil { edited.position = model.snapshot.collections.count }
        edited.name = name.trimmingCharacters(in: .whitespaces)
        edited.symbol = symbol
        model.edit { try $0.save(edited) }
        dismiss()
    }
}
