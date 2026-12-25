import Foundation

/// Removes anything that could act as a credential from text before it is
/// logged, displayed in diagnostics or stored outside the Keychain.
public enum Redactor {
    private static let url = Pattern(#"([a-z][a-z0-9+.\-]*)://([^\s/?#"'<>]+)[^\s"'<>]*"#)
    private static let magnet = Pattern(#"magnet:\?[^\s"'<>]+"#)
    private static let bearer = Pattern(#"(authorization:\s*(?:bearer\s+|basic\s+)?|bearer\s+|api_key=|auth_token=|token=)[^\s&"']+"#)
    private static let longToken = Pattern(#"\b[A-Za-z0-9_\-]{32,}(\.[A-Za-z0-9_\-]+)*\b"#)

    public static func redact(_ text: String) -> String {
        var output = magnet.replacing(in: text, with: "magnet:‹redacted›")
        // User info ("user:pass@host") must not survive in the host part.
        output = Pattern(#"://[^\s/?#"'<>@]*@"#).replacing(in: output, with: "://")
        output = url.replacing(in: output, with: "$1://$2/‹redacted›")
        output = bearer.replacing(in: output, with: "$1‹redacted›")
        return longToken.replacing(in: output, with: "‹redacted›")
    }

    /// The only part of a source URL that may be shown in the interface.
    public static func displayHost(_ url: URL) -> String {
        guard let host = url.host?.lowercased() else { return "Unknown source" }
        if host == "real-debrid.com" || host.hasSuffix(".real-debrid.com") { return "Real-Debrid" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
