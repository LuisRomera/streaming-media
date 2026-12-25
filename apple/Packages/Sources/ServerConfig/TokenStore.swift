import Foundation
import Security

/// Where session tokens live. They never touch `UserDefaults`.
public protocol TokenStore: Sendable {
    func token(for id: UUID) -> String?
    func setToken(_ token: String?, for id: UUID)
}

public struct KeychainTokenStore: TokenStore {
    let service: String
    public init(service: String = "media-server-session") { self.service = service }

    private func query(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id.uuidString]
    }

    public func token(for id: UUID) -> String? {
        var q = query(id)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setToken(_ token: String?, for id: UUID) {
        SecItemDelete(query(id) as CFDictionary)
        guard let token else { return }
        var q = query(id)
        q[kSecValueData] = Data(token.utf8)
        // Background downloads and sync run while the device is locked.
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

public final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [UUID: String] = [:]
    public init() {}
    public func token(for id: UUID) -> String? { lock.withLock { tokens[id] } }
    public func setToken(_ token: String?, for id: UUID) { lock.withLock { tokens[id] = token } }
}
