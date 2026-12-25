import Foundation

/// Everything that can be learned from a release filename.
public struct ReleaseName: Equatable, Sendable, Codable {
    public var title: String = ""
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    public var lastEpisode: Int?
    public var resolution: String?
    public var source: String?
    public var videoCodec: String?
    public var hdr: String?
    public var audio: String?
    public var languages: [String] = []
    public var group: String?
    public var container: String?

    public var isEpisode: Bool { episode != nil }
    public var isSeries: Bool { season != nil || episode != nil }

    public init() {}

    // MARK: Parsing

    private static let siteTag = Pattern(#"^\s*[\[\(\{]?\s*(?:www\.)[\w\-]+\.[a-z]{2,}(?:\.[a-z]{2,})?\s*[\]\)\}]?\s*[-–_.]*\s*"#)
    private static let leadingGroup = Pattern(#"^\s*\[([^\]]{2,30})\]\s*"#)
    private static let seasonEpisode = Pattern(#"(?<![a-z0-9])s(\d{1,2})[\s._\-]*e(?:p)?[\s._]?(\d{1,4})(?:[\s._]?-?[\s._]?e?(?:p)?(\d{1,4})(?![\dpi]))?"#)
    private static let crossEpisode = Pattern(#"(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?:-(?:\d{1,2}x)?(\d{2,3}))?(?![0-9])"#)
    private static let spelledEpisode = Pattern(#"(?:season|stagione|saison|temporada|staffel)[\s._\-]*(\d{1,2})[\s._\-,]*(?:episode|episodio|épisode|capitulo|folge|ep)[\s._\-]*(\d{1,4})"#)
    private static let seasonOnly = Pattern(#"(?<![a-z0-9])(?:s(\d{1,2})(?![a-z0-9])|(?:season|stagione|saison|temporada|staffel)[\s._\-]*(\d{1,2}))"#)
    private static let animeEpisode = Pattern(#"\s-\s(\d{1,4})(?:v\d)?(?=\s|\[|\(|$)"#)
    private static let years = Pattern(#"(?<![0-9])(19[0-9]{2}|20[0-9]{2})(?![0-9pi])"#)

    private static let resolutions: [(Pattern, String)] = [
        (Pattern(#"(?<![a-z0-9])(?:2160p|4k|uhd|3840x\d{3,4})(?![a-z0-9])"#), "2160p"),
        (Pattern(#"(?<![a-z0-9])(?:1440p)(?![a-z0-9])"#), "1440p"),
        (Pattern(#"(?<![a-z0-9])(?:1080[pi]|fhd|1920x\d{3,4})(?![a-z0-9])"#), "1080p"),
        (Pattern(#"(?<![a-z0-9])(?:720[pi]|1280x\d{3,4})(?![a-z0-9])"#), "720p"),
        (Pattern(#"(?<![a-z0-9])(?:576[pi])(?![a-z0-9])"#), "576p"),
        (Pattern(#"(?<![a-z0-9])(?:480[pi])(?![a-z0-9])"#), "480p"),
    ]
    private static let sources: [(Pattern, String)] = [
        (Pattern(#"(?<![a-z0-9])(?:bd|br|blu-?ray|bluray)?[\s._\-]?remux(?![a-z0-9])"#), "Remux"),
        (Pattern(#"(?<![a-z0-9])web[\s._\-]?dl(?![a-z0-9])"#), "WEB-DL"),
        (Pattern(#"(?<![a-z0-9])web[\s._\-]?rip(?![a-z0-9])"#), "WEBRip"),
        (Pattern(#"(?<![a-z0-9])(?:blu[\s._\-]?ray|bd[\s._\-]?rip|br[\s._\-]?rip|bdmux|bdrip)(?![a-z0-9])"#), "Blu-ray"),
        (Pattern(#"(?<![a-z0-9])hdtv(?:rip|mux)?(?![a-z0-9])"#), "HDTV"),
        (Pattern(#"(?<![a-z0-9])(?:dvd[\s._\-]?rip|dvdmux|dvd)(?![a-z0-9])"#), "DVD"),
        (Pattern(#"(?<![a-z0-9])web(?:mux)?(?![a-z0-9])"#, caseSensitive: false), "WEB"),
    ]
    private static let codecs: [(Pattern, String)] = [
        (Pattern(#"(?<![a-z0-9])(?:x[\s.]?265|h[\s.]?265|hevc)(?![0-9])"#), "HEVC"),
        (Pattern(#"(?<![a-z0-9])(?:x[\s.]?264|h[\s.]?264|avc)(?![0-9])"#), "H.264"),
        (Pattern(#"(?<![a-z0-9])av1(?![a-z0-9])"#), "AV1"),
        (Pattern(#"(?<![a-z0-9])vp9(?![a-z0-9])"#), "VP9"),
        (Pattern(#"(?<![a-z0-9])(?:xvid|divx)(?![a-z0-9])"#), "MPEG-4"),
    ]
    private static let hdrTokens: [(Pattern, String)] = [
        (Pattern(#"(?<![a-z0-9])(?:dolby[\s._]?vision|dovi|dv)(?![a-z0-9])"#), "Dolby Vision"),
        (Pattern(#"(?<![a-z0-9])hdr10(?:\+|plus)(?![a-z0-9])"#), "HDR10+"),
        (Pattern(#"(?<![a-z0-9])(?:hdr10|hdr)(?![a-z0-9])"#), "HDR"),
        (Pattern(#"(?<![a-z0-9])hlg(?![a-z0-9])"#), "HLG"),
    ]
    private static let audioTokens: [(Pattern, String)] = [
        (Pattern(#"(?<![a-z0-9])atmos(?![a-z0-9])"#), "Dolby Atmos"),
        (Pattern(#"(?<![a-z0-9])true[\s._\-]?hd(?![a-z])"#), "TrueHD"),
        (Pattern(#"(?<![a-z0-9])dts[\s._\-]?(?:hd|x)(?:[\s._\-]?ma)?(?![a-z])"#), "DTS-HD"),
        (Pattern(#"(?<![a-z0-9])(?:ddp|dd\+|e[\s\-]?ac[\s\-]?3|eac3)(?![a-z])"#), "E-AC-3"),
        (Pattern(#"(?<![a-z0-9])(?:dd(?=[25\s._])|ac[\s\-]?3|dolby[\s._]?digital)(?![a-z])"#), "AC-3"),
        (Pattern(#"(?<![a-z0-9])dts(?![a-z])"#), "DTS"),
        (Pattern(#"(?<![a-z0-9])flac(?![a-z])"#), "FLAC"),
        (Pattern(#"(?<![a-z0-9])opus(?![a-z])"#), "Opus"),
        (Pattern(#"(?<![a-z0-9])aac(?![a-z])"#), "AAC"),
        (Pattern(#"(?<![a-z0-9])mp3(?![a-z])"#), "MP3"),
    ]
    private static let channels = Pattern(#"(?<![0-9])([257]\.[01])(?![0-9])"#)
    private static let languageTokens: [(Pattern, String)] = [
        (Pattern(#"(?<![a-z0-9])(?:multi|dual(?:[\s._\-]?audio)?)(?![a-z0-9])"#), "multi"),
        (Pattern(#"(?<![a-z0-9])(?:ita|italian|italiano)(?![a-z0-9])"#), "it"),
        (Pattern(#"(?<![a-z0-9])(?:eng|english)(?![a-z0-9])"#), "en"),
        (Pattern(#"(?<![a-z0-9])(?:french|truefrench|vff|vfq|vf2|vostfr|fre|fra)(?![a-z0-9])"#), "fr"),
        (Pattern(#"(?<![a-z0-9])(?:german|deutsch|ger|deu)(?![a-z0-9])"#), "de"),
        (Pattern(#"(?<![a-z0-9])(?:spanish|castellano|latino|esp|spa)(?![a-z0-9])"#), "es"),
        (Pattern(#"(?<![a-z0-9])(?:japanese|jap|jpn)(?![a-z0-9])"#), "ja"),
        (Pattern(#"(?<![a-z0-9])(?:korean|kor)(?![a-z0-9])"#), "ko"),
        (Pattern(#"(?<![a-z0-9])(?:portuguese|dublado|por)(?![a-z0-9])"#), "pt"),
        (Pattern(#"(?<![a-z0-9])(?:russian|rus)(?![a-z0-9])"#), "ru"),
        (Pattern(#"(?<![a-z0-9])(?:hindi|hin)(?![a-z0-9])"#), "hi"),
    ]
    /// Words that end a title even though they carry no information worth keeping.
    private static let noise = Pattern(#"(?<![a-z0-9])(?:proper|repack|extended|unrated|remastered|directors?[\s._]cut|imax|internal|limited|complete|completa|10[\s\-]?bit|hdrip|cam|telesync|amzn|nf|dsnp|hmax|atvp|subs?|vost)(?![a-z0-9])"#)
    private static let trailingGroup = Pattern(#"-\s?([A-Za-z0-9][A-Za-z0-9_]{1,24})(?:\[[^\]]*\])?$"#)

    public static func parse(_ filename: String) -> ReleaseName {
        var result = ReleaseName()
        var name = filename.split(separator: "/").last.map(String.init) ?? filename
        let ext = (name as NSString).pathExtension.lowercased()
        if LinkParser.videoExtensions.contains(ext) {
            result.container = ext
            name = (name as NSString).deletingPathExtension
        }
        name = siteTag.replacing(in: name, with: "")
        if let match = leadingGroup.first(in: name) {
            result.group = match.groups[1]
            name.removeSubrange(match.range)
        }

        var cut = name.endIndex // the title ends at the first technical token
        func mark(_ range: Range<String.Index>) { if range.lowerBound > name.startIndex { cut = min(cut, range.lowerBound) } }
        func pick(_ table: [(Pattern, String)]) -> String? {
            var chosen: String?
            for (pattern, label) in table {
                if let match = pattern.first(in: name) { mark(match.range); chosen = chosen ?? label }
            }
            return chosen
        }

        if let match = seasonEpisode.first(in: name) ?? crossEpisode.first(in: name) ?? spelledEpisode.first(in: name) {
            result.season = match.int(1)
            result.episode = match.int(2)
            if match.groups.count > 3, let last = match.int(3), let first = result.episode, last > first, last - first < 50 { result.lastEpisode = last }
            cut = min(cut, match.range.lowerBound)
        } else if let match = seasonOnly.first(in: name), match.range.lowerBound > name.startIndex {
            result.season = match.int(1) ?? match.int(2)
            mark(match.range)
        } else if result.group != nil, let match = animeEpisode.first(in: name) {
            // "[Group] Show - 05 [1080p]" numbers episodes without a season.
            result.season = 1
            result.episode = match.int(1)
            mark(match.range)
        }

        result.resolution = pick(resolutions)
        result.source = pick(sources)
        result.videoCodec = pick(codecs)
        result.hdr = pick(hdrTokens)
        if let audio = pick(audioTokens) {
            let layout = channels.first(in: name)?.groups[1]
            result.audio = layout.map { "\(audio) \($0)" } ?? audio
        }
        if let match = noise.first(in: name), let first = [years, seasonEpisode].compactMap({ $0.first(in: name)?.range.lowerBound }).min(),
           match.range.lowerBound > first { mark(match.range) }

        // Titles may contain years ("Blade Runner 2049 2017", "1917 2019"); the release
        // year is the last one that precedes the technical tokens.
        let candidates = years.all(in: name).filter { $0.range.lowerBound > name.startIndex && $0.range.lowerBound <= cut }
        if let match = candidates.last {
            result.year = match.int(1)
            cut = min(cut, match.range.lowerBound)
        } else if let match = years.all(in: name).first(where: { $0.range.lowerBound > name.startIndex }) {
            result.year = match.int(1)
        }

        // Three-letter language codes are only trusted outside the title.
        let tail = String(name[cut...])
        for (pattern, code) in languageTokens where pattern.matches(tail) { result.languages.append(code) }
        if result.group == nil, let match = trailingGroup.first(in: tail) {
            let group = match.groups[1] ?? ""
            if !["DL", "Rip", "HD", "Ray", "MA", "bit"].contains(group) { result.group = group }
        }

        var title = String(name[..<cut])
        if result.year == nil, result.resolution == nil, result.season == nil, let match = languageTokens.dropFirst().compactMap({ $0.0.first(in: title) }).first,
           title.contains(".") { title = String(title[..<match.range.lowerBound]) }
        result.title = clean(title)
        if result.title.isEmpty { result.title = clean(name) }
        return result
    }

    static func clean(_ raw: String) -> String {
        var text = raw
        // Dots separate words only when the name does not already use spaces.
        if !text.trimmingCharacters(in: .whitespaces).contains(" ") { text = text.replacingOccurrences(of: ".", with: " ") }
        text = text.replacingOccurrences(of: "_", with: " ")
        text = Pattern(#"[\(\[\{][^\)\]\}]*$"#).replacing(in: text, with: "")
        text = Pattern(#"\s+"#).replacing(in: text, with: " ")
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " .-–_([{,:"))
    }
}

public enum TitleNormalizer {
    /// Case, accent and punctuation insensitive form used for matching and duplicates.
    public static func key(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.joined(separator: " ")
    }

    /// Sorting form that ignores a leading article.
    public static func sortKey(_ title: String) -> String {
        let key = key(title)
        for article in ["the ", "a ", "an ", "il ", "lo ", "la ", "i ", "gli ", "le ", "un ", "una "] where key.hasPrefix(article) && key.count > article.count {
            return String(key.dropFirst(article.count))
        }
        return key
    }
}
