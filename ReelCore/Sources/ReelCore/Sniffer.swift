import Foundation

public enum MediaContainer: String, Codable, Sendable {
    case matroska, mp4, quickTime, transportStream, avi, flv, asf, mpegProgram, ogg

    public var preferredExtension: String {
        switch self {
        case .matroska: return "mkv"
        case .mp4: return "mp4"
        case .quickTime: return "mov"
        case .transportStream: return "ts"
        case .avi: return "avi"
        case .flv: return "flv"
        case .asf: return "wmv"
        case .mpegProgram: return "mpg"
        case .ogg: return "ogv"
        }
    }

    /// Identifies a video by its first bytes, whatever its name or MIME type claims.
    public static func detect(_ data: Data) -> MediaContainer? {
        let bytes = [UInt8](data.prefix(1024))
        guard bytes.count >= 12 else { return nil }
        func ascii(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return .matroska }
        if ascii(4..<8) == "ftyp" { return ascii(8..<12) == "qt  " ? .quickTime : .mp4 }
        if ["moov", "mdat", "wide", "free", "skip"].contains(ascii(4..<8)) { return .quickTime }
        if ascii(0..<4) == "RIFF", ascii(8..<12) == "AVI " { return .avi }
        if ascii(0..<3) == "FLV" { return .flv }
        if bytes.starts(with: [0x30, 0x26, 0xB2, 0x75]) { return .asf }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0xBA]) { return .mpegProgram }
        if ascii(0..<4) == "OggS" { return .ogg }
        for stride in [188, 192, 204] {
            let offset = stride == 192 ? 4 : 0
            if bytes.count > stride * 2 + offset, [0, 1, 2].allSatisfy({ bytes[$0 * stride + offset] == 0x47 }) { return .transportStream }
        }
        return nil
    }
}

/// Fast, stable 64-bit hash. Recognises "the same file again"; not for security.
public enum Fingerprint {
    public static func of(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
}
