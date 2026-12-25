import Foundation

/// Small wrapper around NSRegularExpression so patterns are compiled once and
/// behave identically on iOS, macOS and Linux.
struct Pattern: @unchecked Sendable {
    private let regex: NSRegularExpression

    init(_ pattern: String, caseSensitive: Bool = false) {
        // Patterns are literals in this module; a malformed one is a programmer error.
        regex = try! NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive])
    }

    struct Match {
        let range: Range<String.Index>
        let groups: [String?]
        func int(_ index: Int) -> Int? {
            guard index < groups.count, let text = groups[index] else { return nil }
            return Int(text)
        }
    }

    func all(in text: String) -> [Match] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            let groups = (0..<result.numberOfRanges).map { index -> String? in
                Range(result.range(at: index), in: text).map { String(text[$0]) }
            }
            return Match(range: range, groups: groups)
        }
    }

    func first(in text: String) -> Match? { all(in: text).first }
    func matches(_ text: String) -> Bool { first(in: text) != nil }

    func replacing(in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
