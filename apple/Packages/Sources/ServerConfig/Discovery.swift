import Foundation
import Network
import Observation

/// Web servers announced through Bonjour. A shortcut only: many networks and containers block it.
@MainActor @Observable
public final class ServerDiscovery {
    public struct Found: Identifiable, Hashable, Sendable {
        public var name: String
        public var url: URL
        public var id: String { name }
    }
    public static let services = ["_media-server._tcp", "_http._tcp"]

    public private(set) var servers: [Found] = []
    @ObservationIgnored private var browsers: [NWBrowser] = []
    @ObservationIgnored private var resolving: [String: NWConnection] = [:]
    /// Tells media servers from printers and routers.
    @ObservationIgnored private let accepts: @Sendable (URL) async -> Bool

    public init(accepts: @escaping @Sendable (URL) async -> Bool) { self.accepts = accepts }

    public func start() {
        guard browsers.isEmpty else { return }
        for type in Self.services {
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let endpoints = results.map(\.endpoint)
                Task { @MainActor in endpoints.forEach { self?.resolve($0) } }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    public func stop() {
        browsers.forEach { $0.cancel() }
        resolving.values.forEach { $0.cancel() }
        browsers = []
        resolving = [:]
    }

    /// Bonjour gives a service name; connecting reveals its address and port.
    private func resolve(_ endpoint: NWEndpoint) {
        guard case .service(let name, _, _, _) = endpoint, resolving[name] == nil else { return }
        let connection = NWConnection(to: endpoint, using: .tcp)
        resolving[name] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard case .ready = state else { return }
            let remote = connection?.currentPath?.remoteEndpoint
            connection?.cancel()
            guard case .hostPort(let host, let port)? = remote else { return }
            // Interface scopes ("fe80::1%en0") can't be used in a URL.
            let address = "\(host)".split(separator: "%").first.map(String.init) ?? ""
            let text = address.contains(":") ? "http://[\(address)]:\(port)" : "http://\(address):\(port)"
            Task { @MainActor in await self?.check(name: name, text) }
        }
        connection.start(queue: .main)
    }

    private func check(name: String, _ text: String) async {
        guard let url = try? ServerAddress.normalize(text), await accepts(url),
              !servers.contains(where: { $0.url == url }) else { return }
        servers.append(Found(name: name, url: url))
    }
}
