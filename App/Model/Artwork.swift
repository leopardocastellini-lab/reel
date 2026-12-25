import ImageIO
import ReelCore
import SwiftUI

/// Posters and backdrops, kept on disk so the library looks complete offline.
final class ArtworkStore: @unchecked Sendable {
    static let shared = ArtworkStore()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    var folder: URL?

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
        memory.totalCostLimit = 120 << 20
    }

    private func file(for address: String) -> URL? { folder?.appendingPathComponent(Fingerprint.of(Data(address.utf8)) + ".img") }

    func cached(_ address: String, width: CGFloat) -> UIImage? { memory.object(forKey: "\(address)@\(Int(width))" as NSString) }

    func image(_ address: String, width: CGFloat) async -> UIImage? {
        if let image = cached(address, width: width) { return image }
        guard let url = await stored(address) else { return nil }
        let image = await Task.detached(priority: .userInitiated) { Self.decode(url, width: width) }.value
        if let image { memory.setObject(image, forKey: "\(address)@\(Int(width))" as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4)) }
        return image
    }

    /// Makes sure a picture is on disk, downloading it at most once.
    @discardableResult
    func stored(_ address: String) async -> URL? {
        guard let folder else { return nil }
        if address.hasPrefix("custom:") { return folder.appendingPathComponent(String(address.dropFirst(7))) }
        guard let file = file(for: address) else { return nil }
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard let url = URL(string: address), url.scheme == "https", let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, CGImageSourceCreateWithData(data as CFData, nil).map(CGImageSourceGetCount) ?? 0 > 0 else { return nil }
        try? data.write(to: file, options: .atomic)
        return file
    }

    /// Decodes straight to the needed size; full posters would waste memory in a grid.
    private static func decode(_ url: URL, width: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: Int(width * 1.6)]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    func saveCustomPoster(_ data: Data) -> String? {
        guard let folder, UIImage(data: data) != nil else { return nil }
        let name = "custom-\(UUID().uuidString.lowercased()).img"
        return (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) == nil ? nil : name
    }

    /// Posters chosen by the user cannot be downloaded again, so they stay.
    func clear() {
        memory.removeAllObjects()
        guard let folder else { return }
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !url.lastPathComponent.hasPrefix("custom-") {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

extension MediaTitle {
    var posterAddress: String? { customPoster.map { "custom:\($0)" } ?? posterURL }
}
