import Foundation
#if canImport(Security)
import Security
#endif

public enum SecretKey {
    public static let realDebridToken = "realdebrid.token"
    public static let tmdbKey = "tmdb.key"
    public static func source(_ id: String) -> String { "source.\(id)" }
    public static func resolved(_ downloadID: String) -> String { "resolved.\(downloadID)" }
}

public protocol SecretStore: Sendable {
    func data(for key: String) -> Data?
    func set(_ data: Data?, for key: String) throws
}

public struct SecretError: Error, Equatable { public let status: Int32 }

extension SecretStore {
    public func string(for key: String) -> String? { data(for: key).map { String(decoding: $0, as: UTF8.self) } }
    public func set(_ string: String?, for key: String) throws { try set(string.map { Data($0.utf8) }, for: key) }
    public func source(_ id: String) -> SourceSecret? { data(for: SecretKey.source(id)).flatMap { try? JSONDecoder().decode(SourceSecret.self, from: $0) } }
    public func set(_ secret: SourceSecret?, forSource id: String) throws { try set(secret.map { try JSONEncoder().encode($0) }, for: SecretKey.source(id)) }
}

/// For tests, and nowhere else.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func data(for key: String) -> Data? { lock.withLock { values[key] } }
    public func set(_ data: Data?, for key: String) throws { lock.withLock { values[key] = data } }
    public var keys: [String] { lock.withLock { values.keys.sorted() } }
}

#if canImport(Security)
/// Secrets stay on this device, and are readable while it is locked so that
/// background downloads can continue.
public struct KeychainSecretStore: SecretStore {
    private let service: String
    public init(service: String = "reel") { self.service = service }

    private func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
    }

    public func data(for key: String) -> Data? {
        var query = query(key)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    public func set(_ data: Data?, for key: String) throws {
        guard let data else {
            let status = SecItemDelete(query(key) as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound { throw SecretError(status: status) }
            return
        }
        let attributes: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query(key).merging(attributes) { $1 } as CFDictionary, nil) }
        if status != errSecSuccess { throw SecretError(status: status) }
    }
}
#endif
