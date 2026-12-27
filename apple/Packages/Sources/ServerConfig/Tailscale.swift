import Foundation

/// The application of Tailscale has the account and makes the connection. Systems of Apple don't let another
/// application change it, except through the actions that it gives to Shortcuts.
public enum Tailscale {
    /// Its addresses, 100.64.0.0/10. Some mobile networks use them too, but not in a tunnel.
    public static func owns(address: String, interface: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { UInt8($0) }
        return interface.hasPrefix("utun") && parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// Whether this device is connected now.
    public static var isConnected: Bool {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0?.pointee.ifa_next }).contains { item in
            guard let i = item?.pointee, let address = i.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), i.ifa_flags & UInt32(IFF_UP) != 0 else { return false }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return false }
            return owns(address: String(cString: text), interface: String(cString: i.ifa_name))
        }
    }

    /// Shortcuts that the person makes once, each with a single action of Tailscale.
    public enum Shortcut: String, CaseIterable, Identifiable, Sendable {
        case toggle = "Tailscale On Off"
        case exitNode = "Tailscale Exit Node"
        case noExitNode = "Tailscale No Exit Node"
        public var id: Self { self }
        /// The name of the action inside Shortcuts.
        public var action: String { switch self { case .toggle: "Toggle"; case .exitNode: "Use Exit Node"; case .noExitNode: "Stop Using Exit Node" } }

        /// Runs it. With `returning`, that address is opened when it ends.
        public func url(returning: URL? = nil) -> URL {
            var c = URLComponents()
            c.scheme = "shortcuts"
            c.queryItems = [.init(name: "name", value: rawValue)]
            if let returning {
                c.host = "x-callback-url"
                c.path = "/run-shortcut"
                c.queryItems! += ["x-success", "x-cancel"].map { .init(name: $0, value: returning.absoluteString) }
            } else { c.host = "run-shortcut" }
            return c.url!
        }
    }
    public static let newShortcut = URL(string: "shortcuts://create-shortcut")!
    public static let download = URL(string: "https://tailscale.com/download")!
}
