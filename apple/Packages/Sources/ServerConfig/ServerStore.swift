import Foundation
import Observation

public struct ServerProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var baseURL: URL
    /// Used when `baseURL` can't be reached, typically a public https address.
    public var fallbackURL: URL?
    public var lastVerified: Date?
    public var latencyMs: Int?
    public var version: String?

    public init(id: UUID = UUID(), name: String, baseURL: URL, fallbackURL: URL? = nil, lastVerified: Date? = nil,
                latencyMs: Int? = nil, version: String? = nil) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.fallbackURL = fallbackURL
        self.lastVerified = lastVerified
        self.latencyMs = latencyMs
        self.version = version
    }
    public var urls: [URL] { [baseURL] + (fallbackURL.map { [$0] } ?? []) }
}

/// Saved servers. Tokens are kept apart, in the Keychain.
@MainActor @Observable
public final class ServerStore {
    public private(set) var profiles: [ServerProfile]
    public private(set) var activeID: UUID?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let tokens: any TokenStore

    private static let profilesKey = "servers"
    private static let activeKey = "activeServer"

    public init(defaults: UserDefaults = .standard, tokens: any TokenStore = KeychainTokenStore()) {
        self.defaults = defaults
        self.tokens = tokens
        profiles = defaults.data(forKey: Self.profilesKey)
            .flatMap { try? JSONDecoder().decode([ServerProfile].self, from: $0) } ?? []
        activeID = defaults.string(forKey: Self.activeKey).flatMap(UUID.init)
        if active == nil { activeID = profiles.first?.id }
    }

    public var active: ServerProfile? { profiles.first { $0.id == activeID } }
    public func token(for id: UUID) -> String? { tokens.token(for: id) }

    /// Adds or updates a server. A nil `token` keeps the saved one.
    public func save(_ profile: ServerProfile, token: String? = nil) {
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile } else { profiles.append(profile) }
        if let token { tokens.setToken(token, for: profile.id) }
        if activeID == nil { activeID = profile.id }
        persist()
    }
    public func select(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeID = id
        persist()
    }
    public func signOut(_ id: UUID) { tokens.setToken(nil, for: id) }
    public func remove(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        tokens.setToken(nil, for: id)
        if activeID == id { activeID = profiles.first?.id }
        persist()
    }
    private func persist() {
        defaults.set(try? JSONEncoder().encode(profiles), forKey: Self.profilesKey)
        defaults.set(activeID?.uuidString, forKey: Self.activeKey)
    }
}

/// Chooses between the addresses of a profile.
public enum HostSelection {
    /// Tries every address at once and returns the first one of the list that answers, so that a
    /// dead LAN address costs nothing when the remote one is already known to work.
    public static func firstReachable(
        _ urls: [URL], grace: Duration = .milliseconds(700), probe: @escaping @Sendable (URL) async -> Bool
    ) async -> URL? {
        guard urls.count > 1 else {
            guard let only = urls.first else { return nil }
            return await probe(only) ? only : nil
        }
        return await withTaskGroup(of: (Int, Bool)?.self) { group in
            for (i, url) in urls.enumerated() { group.addTask { (i, await probe(url)) } }
            defer { group.cancelAll() }
            var results = [Bool?](repeating: nil, count: urls.count)
            var timerStarted = false
            while let next = await group.next() {
                if let (i, ok) = next { results[i] = ok } else {
                    // The preferred address had its chance.
                    return results.firstIndex(of: true).map { urls[$0] }
                }
                if let i = results.firstIndex(where: { $0 != false }), results[i] == true { return urls[i] }
                if results.contains(true), !timerStarted {
                    timerStarted = true
                    group.addTask {
                        try? await Task.sleep(for: grace)
                        return nil
                    }
                }
            }
            return nil
        }
    }
}
