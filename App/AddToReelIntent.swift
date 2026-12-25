import AppIntents
import ReelCore

/// The "Add to Reel" action in the Shortcuts app.
struct AddToReelIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Reel"
    static let description = IntentDescription("Opens Reel's import screen for a video link.")
    static let openAppWhenRun = true

    // Text rather than URL: Shortcuts converts links to text by itself, and
    // shared text that merely contains a link works as well.
    @Parameter(title: "Link", description: "A video link, or text containing one.", inputOptions: String.IntentInputOptions(keyboardType: .URL, capitalizationType: .none, autocorrect: false))
    var link: String

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$link) to Reel") }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.beginImport(text: link)
        return .result()
    }
}

struct ReelShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddToReelIntent(), phrases: ["Add a link to \(.applicationName)"], shortTitle: "Add to Reel", systemImageName: "plus.rectangle.on.rectangle")
    }
}
