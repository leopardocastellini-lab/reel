import ReelCore
import SwiftUI

enum Theme {
    static let accent = Color("AccentColor")
    static let background = Color("Background")
    static let surface = Color("Surface")
    static let radius: CGFloat = 10
    static let margin: CGFloat = 28

    static func margin(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat { sizeClass == .compact ? 18 : margin }
}

extension View {
    func card() -> some View { background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)) }
}

/// A picture from the offline cache that fades in once, and only when it had to load.
struct Artwork: View {
    let address: String?
    let width: CGFloat
    /// Shown while there is no picture, where an empty box would look broken.
    var symbol: String?
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The picture fills whatever frame it is given without influencing it.
        Color.clear.overlay {
            if let shown = image ?? address.flatMap({ ArtworkStore.shared.cached($0, width: width * scale) }) {
                Image(uiImage: shown).resizable().scaledToFill().transition(.opacity)
            } else if let symbol { Image(systemName: symbol).font(.title2.weight(.light)).foregroundStyle(.tertiary) }
        }
        .clipped()
        .task(id: address) {
            guard let address else { image = nil; return }
            if let hit = ArtworkStore.shared.cached(address, width: width * scale) { image = hit; return }
            image = nil
            let loaded = await ArtworkStore.shared.image(address, width: width * scale)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { image = loaded }
        }
        .accessibilityHidden(true)
    }
}

/// Poster in the usual 2:3 shape. Without artwork the title itself becomes the cover.
struct Poster: View {
    let title: MediaTitle
    var width: CGFloat = 200

    var body: some View {
        ZStack {
            Rectangle().fill(tint)
            Text(title.displayTitle)
                .font(.system(size: max(11, width * 0.095), weight: .semibold, design: .serif))
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.leading)
                .lineLimit(5)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(width * 0.08)
            Artwork(address: title.posterAddress, width: width)
        }
        .aspectRatio(2 / 3, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5) }
    }

    private var tint: Color {
        let hash = title.displayTitle.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.28, brightness: 0.30)
    }
}

/// The small mark on a poster. Only offline items and running downloads get one.
struct StatusBadge: View {
    @Environment(AppModel.self) private var model
    let item: LibraryEntry

    var body: some View {
        Group {
            if let active = item.playables.compactMap(\.preferred).first(where: { [.downloading, .resolving].contains($0.status) }) {
                ProgressRing(fraction: model.progress[active.id]?.fraction ?? active.download?.plan.map { $0.total > 0 ? Double($0.completedBytes) / Double($0.total) : 0 } ?? 0)
                    .frame(width: 17, height: 17).accessibilityLabel("Downloading")
            } else if item.isDownloaded {
                Image(systemName: "arrow.down").font(.system(size: 10, weight: .heavy)).foregroundStyle(Theme.accent)
                    .frame(width: 17, height: 17).accessibilityLabel("Available offline")
            } else if item.playables.contains(where: { [.failed, .sourceExpired].contains($0.status) }) {
                Image(systemName: "exclamationmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.orange)
                    .frame(width: 17, height: 17).accessibilityLabel("Needs attention")
            } else { EmptyView() }
        }
        .padding(5)
        .background(.black.opacity(0.72), in: Circle())
        .padding(7)
    }

    static func isVisible(_ item: LibraryEntry) -> Bool {
        item.isDownloaded || item.playables.contains { [.downloading, .resolving, .failed, .sourceExpired].contains($0.status) }
    }
}

struct ProgressRing: View {
    let fraction: Double
    var lineWidth: CGFloat = 2.5
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: lineWidth)
            Circle().trim(from: 0, to: max(0.02, fraction)).stroke(Theme.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .animation(.linear(duration: 0.4), value: fraction)
    }
}

struct ProgressLine: View {
    let fraction: Double
    var height: CGFloat = 3
    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.primary.opacity(0.16))
            Capsule().fill(Theme.accent).frame(width: max(height, proxy.size.width * min(1, max(0, fraction))))
        }
        .frame(height: height)
        .animation(.linear(duration: 0.4), value: fraction)
        .accessibilityElement()
        .accessibilityValue(Text(fraction.formatted(.percent.precision(.fractionLength(0)))))
    }
}

struct PosterCard: View {
    let item: LibraryEntry
    var width: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Poster(title: item.title, width: width)
                .overlay(alignment: .bottomTrailing) { if StatusBadge.isVisible(item) { StatusBadge(item: item) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title.displayTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                HStack(spacing: 4) {
                    if item.isWatched { Image(systemName: "checkmark").font(.caption2.weight(.bold)).accessibilityLabel("Watched") }
                    Text(item.subtitle).lineLimit(1)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
        .hoverEffect(.lift)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

extension LibraryEntry {
    var subtitle: String {
        if title.kind == .show { return String(localized: "\(playables.count) episodes") }
        return title.year.map(String.init) ?? " "
    }

    /// "2024 · 1h 42m · Drama, Crime"
    var facts: String {
        var parts: [String] = []
        if let year = title.year { parts.append(String(year)) }
        if title.kind == .show { parts.append(String(localized: "\(seasons.count) seasons")) } else if let minutes = title.runtimeMinutes, minutes > 0 { parts.append(Format.runtime(minutes)) }
        if !title.genres.isEmpty { parts.append(title.genres.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: "  ·  ")
    }
}

enum Format {
    private typealias Units = Set<Duration.UnitsFormatStyle.Unit>

    static func runtime(_ minutes: Int) -> String {
        let units: Units = minutes >= 60 ? [.hours, .minutes] : [.minutes]
        return Duration.seconds(minutes * 60).formatted(.units(allowed: units, width: .narrow))
    }
    static func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file)) }
    static func speed(_ value: Double) -> String { "\(bytes(Int64(value)))/s" }
    static func remaining(_ seconds: Double) -> String {
        let units: Units = seconds >= 3600 ? [.hours, .minutes] : seconds >= 60 ? [.minutes] : [.seconds]
        return Duration.seconds(max(1, seconds)).formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2))
    }
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
    /// Providers send "2025-02-01".
    static func date(_ text: String) -> String {
        guard let date = try? Date(text, strategy: .iso8601.year().month().day()) else { return text }
        return date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
    }
    static func language(_ code: String) -> String {
        code == "multi" ? String(localized: "Multiple languages") : Locale.current.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code.uppercased()
    }
}

/// Light on dark and dark on light: the one button that matters on a screen.
struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var wide = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .padding(.horizontal, 26).frame(minWidth: 150, maxWidth: wide ? .infinity : nil, minHeight: 50)
            .background(Color.primary.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(.rect)
            .hoverEffect(.highlight)
    }
}

struct QuietButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var wide = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 20).frame(maxWidth: wide ? .infinity : nil, minHeight: 50)
            .background(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.1), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(.rect)
            .hoverEffect(.highlight)
    }
}

struct RoundIconButton: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
            .frame(width: 50, height: 50)
            .background(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.1), in: Circle())
            .contentShape(.circle)
            .hoverEffect(.highlight)
    }
}

struct ToastView: View {
    let toast: Toast
    var body: some View {
        Label(toast.text, systemImage: toast.symbol)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
            .padding(.bottom, 24).padding(.horizontal, 20)
    }
}
