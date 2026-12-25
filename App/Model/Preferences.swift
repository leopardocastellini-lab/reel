import OSLog
import ReelCore
import SwiftUI

enum Preference {
    static let appearance = "appearance"
    static let language = "metadataLanguage"
    static let simultaneous = "simultaneousDownloads"
    static let wifiOnly = "wifiOnly"
    static let reserve = "storageReserveGB"
    static let notify = "notifyWhenFinished"
    static let autoplay = "autoplayNext"
    static let skip = "skipSeconds"
    static let engine = "playbackEngine"
    static let onboarded = "onboarded"
    static let recentAudio = "preferredAudioLanguage"
    static let recentSubtitle = "preferredSubtitleLanguage"

    static func register() {
        let italian = Locale.preferredLanguages.first?.hasPrefix("it") == true
        UserDefaults.standard.register(defaults: [
            language: italian ? "it-IT" : "en-US", simultaneous: 2, wifiOnly: true, reserve: 2, notify: true, autoplay: true, skip: 10,
        ])
    }

    static var downloadSettings: DownloadSettings {
        let defaults = UserDefaults.standard
        var settings = DownloadSettings()
        settings.simultaneous = defaults.integer(forKey: simultaneous)
        settings.wifiOnly = defaults.bool(forKey: wifiOnly)
        settings.reserve = Int64(defaults.integer(forKey: reserve)) << 30
        return settings
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: Self { self }
    var colorScheme: ColorScheme? { self == .dark ? .dark : self == .light ? .light : nil }
    var label: LocalizedStringKey { self == .dark ? "Dark" : self == .light ? "Light" : "Match System" }
}

enum EnginePreference: String, CaseIterable, Identifiable {
    case automatic, vlc
    var id: Self { self }
    var label: LocalizedStringKey { self == .automatic ? "Automatic" : "Always VLC" }
}

/// Recent events for troubleshooting. Everything passes through the redactor first.
final class EventLog: @unchecked Sendable {
    static let shared = EventLog()
    private let lock = NSLock()
    private var lines: [String] = []
    private let system = Logger(subsystem: "app.reel", category: "events")

    func add(_ message: String) {
        let line = "\(Date().formatted(.iso8601)) \(Redactor.redact(message))"
        system.notice("\(line, privacy: .public)") // Already redacted.
        lock.withLock {
            lines.append(line)
            if lines.count > 400 { lines.removeFirst(lines.count - 400) }
        }
    }

    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}
