import ReelCore
import UIKit
import UniformTypeIdentifiers

/// "Add to Reel" in the share sheet. Finds the link and hands it to the app,
/// which shows the import screen. It has no interface of its own on success.
final class ShareViewController: UIViewController {
    private let label = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        Task { await handOver() }
    }

    private func handOver() async {
        guard let text = await sharedText(), (try? LinkParser.parse(text)) != nil, let url = AppLink.importing(text) else {
            fail(String(localized: "There is no video link in what you shared.")); return
        }
        if await open(url) { extensionContext?.completeRequest(returningItems: nil); return }
        // Reel could not be opened from here: leave the link where its Paste button finds it, for two minutes.
        UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        fail(String(localized: "Link copied. Open Reel, tap + and paste it."))
    }

    /// Links can arrive as URLs or as text, and Stremio may attach both.
    private func sharedText() async -> String? {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var found: [String] = []
        for provider in providers {
            for type in [UTType.url, .plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                let item = try? await provider.loadItem(forTypeIdentifier: type.identifier)
                if let url = item as? URL { found.append(url.absoluteString) } else if let text = item as? String { found.append(text) } else if let data = item as? Data { found.append(String(decoding: data, as: UTF8.self)) }
            }
        }
        return found.isEmpty ? nil : found.joined(separator: "\n")
    }

    /// Extensions have no direct way to open their app; the application object is
    /// reached through the responder chain.
    private func open(_ url: URL) async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                return await withCheckedContinuation { continuation in application.open(url, options: [:]) { continuation.resume(returning: $0) } }
            }
            responder = current.next
        }
        return false
    }

    private func fail(_ message: String) {
        let alert = UIAlertController(title: "Reel", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) })
        present(alert, animated: true)
    }
}
