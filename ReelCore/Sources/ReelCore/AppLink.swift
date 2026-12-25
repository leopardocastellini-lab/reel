import Foundation

/// `reel://` addresses, used by the share extension and by Shortcuts.
public enum AppLink {
    /// Shared text may contain more than a link, so it travels whole.
    public static func importing(_ text: String) -> URL? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: "reel://import?text=\($0)") }
    }

    /// The shared text inside an address the app was opened with.
    public static func sharedText(in url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "reel" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return items.first { $0.name == "text" || $0.name == "url" }?.value
        }
        return url.isFileURL ? nil : url.absoluteString
    }
}
