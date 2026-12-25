import Foundation

public enum APIError: LocalizedError, Equatable, Sendable {
    /// The server can't be reached.
    case offline
    case unauthorized
    /// The server answered with an error and this explanation.
    case server(status: Int, message: String)
    case notAMediaServer
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .offline: "The server can't be reached."
        case .unauthorized: "Sign in again to continue."
        case .server(_, let message): message
        case .notAMediaServer: "There is a server at this address, but it isn't a media server."
        case .badResponse(let detail): "The server sent something unexpected (\(detail))."
        }
    }
    public var status: Int? { if case .server(let s, _) = self { s } else { nil } }

    static func from(_ error: Error) -> Error {
        guard let e = error as? URLError else { return error }
        switch e.code {
        case .cancelled: return CancellationError()
        case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut,
             .networkConnectionLost, .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed,
             .resourceUnavailable:
            return APIError.offline
        default: return e
        }
    }
}

/// When a request is worth repeating.
public struct RetryPolicy: Sendable {
    public var attempts: Int
    public var baseDelay: Duration
    public init(attempts: Int = 3, baseDelay: Duration = .milliseconds(300)) {
        self.attempts = attempts
        self.baseDelay = baseDelay
    }
    public static let none = RetryPolicy(attempts: 1)

    /// Only requests that can safely run twice are repeated.
    func delay(after attempt: Int, method: String, error: Error) -> Duration? {
        guard attempt < attempts, method == "GET" || method == "PUT" else { return nil }
        let transient = switch error {
        case let e as URLError: [.timedOut, .networkConnectionLost].contains(e.code)
        case let e as APIError: [502, 503, 504].contains(e.status ?? 0)
        default: false
        }
        return transient ? baseDelay * (1 << (attempt - 1)) : nil
    }
}
