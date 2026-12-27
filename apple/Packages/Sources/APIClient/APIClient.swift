import CoreModels
import Foundation
import ServerConfig

/// Address and session of the server in use. A value, so that players and image loaders can build
/// requests without waiting for the client.
public struct Connection: Sendable, Hashable, Codable {
    public static let cookieName = "sm_session"
    public var baseURL: URL
    public var token: String?
    public init(baseURL: URL, token: String?) {
        self.baseURL = baseURL
        self.token = token
    }

    /// `path` is relative to `/api` unless it already starts with it.
    public func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        parts.percentEncodedPath += (path.hasPrefix("/api/") ? "" : "/api")
            + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)
        if !query.isEmpty {
            parts.queryItems = query
            // "+" means a space in queries, and URLComponents leaves it as it is.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return parts.url ?? baseURL
    }
    public func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        // The session must never reach another host.
        if let token, url.host() == baseURL.host(), url.port == baseURL.port {
            r.setValue("\(Self.cookieName)=\(token)", forHTTPHeaderField: "Cookie")
        }
        return r
    }
    public var cookies: [HTTPCookie] {
        guard let token, let host = baseURL.host() else { return [] }
        return [HTTPCookie(properties: [.name: Self.cookieName, .value: token, .domain: host, .path: "/"])].compactMap(\.self)
    }

    public enum ThumbSize: String, Sendable, CaseIterable { case small = "sm", medium = "md", large = "lg" }
    public func stream(_ file: MediaID, compatible: Bool = false) -> URL {
        url("/files/\(file)/stream", compatible ? [.init(name: "compatible", value: "true")] : [])
    }
    /// Playlist of a song in short pieces. Servers from before 1.4 don't have it.
    public func song(_ file: MediaID) -> URL { url("/files/\(file)/song/index.m3u8") }
    public func thumb(_ file: MediaID, _ size: ThumbSize) -> URL { url("/files/\(file)/thumb/\(size.rawValue)") }
    public func artwork(_ name: String) -> URL { url("/artwork/\(name)") }
    public func subtitles(_ file: MediaID, track: String) -> URL { url("/files/\(file)/subtitles/\(track)") }
}

/// Result of checking an address before saving it.
public struct ServerProbe: Sendable, Equatable {
    public var url: URL
    public var latencyMs: Int
    public var authEnabled: Bool
    public var authenticated: Bool
    public var version: String?
}

public actor APIClient {
    public private(set) var connection: Connection
    private var urls: [URL]
    private let session: URLSession
    private let retry: RetryPolicy
    private var switching: Task<URL?, Never>?

    /// Called with the new connection after changing to another address of the same server.
    private var onSwitch: (@Sendable (Connection) -> Void)?

    public init(connection: Connection, alternatives: [URL] = [], retry: RetryPolicy = .init(),
                configuration: URLSessionConfiguration = APIClient.configuration()) {
        self.connection = connection
        urls = alternatives.contains(connection.baseURL) ? alternatives : [connection.baseURL] + alternatives
        session = URLSession(configuration: configuration)
        self.retry = retry
    }

    public static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        // The session cookie is added by hand from the Keychain, and answers are cached in the store.
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        return c
    }

    /// Another address of the same server, for when the others can't be reached.
    public func add(alternative url: URL) { if !urls.contains(url) { urls.append(url) } }

    public func onConnectionChange(_ action: @escaping @Sendable (Connection) -> Void) { onSwitch = action }

    // Requests ---------------------------------------------------------------

    private struct Failure: Decodable { var error: String }

    private func check(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse("no HTTP status") }
        guard !(200..<300).contains(http.statusCode) else { return }
        if http.statusCode == 401 { throw APIError.unauthorized }
        let message = (try? JSONDecoder().decode(Failure.self, from: data))?.error
        throw APIError.server(status: http.statusCode, message: message ?? "The server answered with error \(http.statusCode).")
    }

    private func once(_ method: String, _ path: String, _ query: [URLQueryItem], _ body: Data?, type: String,
                      timeout: TimeInterval?) async throws -> Data {
        var request = connection.request(connection.url(path, query))
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        if let body {
            request.httpBody = body
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        try check(data, response)
        return data
    }

    /// Raw answer, so that callers can keep it for offline use.
    public func data(_ method: String = "GET", _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                     type: String = "application/json", timeout: TimeInterval? = nil) async throws -> Data {
        var attempt = 0
        var switched = false
        while true {
            attempt += 1
            let used = connection.baseURL
            do {
                return try await once(method, path, query, body, type: type, timeout: timeout)
            } catch {
                try Task.checkCancellation()
                if let delay = retry.delay(after: attempt, method: method, error: error) {
                    try await Task.sleep(for: delay)
                    continue
                }
                let translated = APIError.from(error)
                // Away from home: change to the other address. Nothing was sent, so repeating is safe.
                if translated as? APIError == .offline, urls.count > 1, !switched,
                   method == "GET" || (error as? URLError)?.code != .networkConnectionLost {
                    switched = true
                    if connection.baseURL == used { await reconnect() }
                    if connection.baseURL != used {
                        attempt = 0
                        continue
                    }
                }
                throw translated
            }
        }
    }

    // `nonisolated` keeps decoding away from the actor, so a large answer doesn't hold up others.
    public nonisolated func get<T: Decodable & Sendable>(_ path: String, _ query: [URLQueryItem] = [], as type: T.Type = T.self) async throws -> T {
        try Self.decode(T.self, await data("GET", path, query: query))
    }

    @discardableResult
    public nonisolated func send<T: Decodable & Sendable>(_ method: String, _ path: String, _ body: some Encodable & Sendable,
                                                          timeout: TimeInterval? = nil, as type: T.Type = T.self) async throws -> T {
        try Self.decode(T.self, await data(method, path, body: ServerJSON.encode(body), timeout: timeout))
    }
    public nonisolated func delete(_ path: String) async throws { _ = try await data("DELETE", path) }

    public static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try ServerJSON.decode(type, from: data) } catch let DecodingError.keyNotFound(key, _) {
            throw APIError.badResponse("missing \(key.stringValue)")
        } catch is DecodingError { throw APIError.badResponse("\(T.self)") }
    }

    // Reachability -------------------------------------------------------------

    /// Picks the best address that answers; the first one is preferred.
    @discardableResult
    public func reconnect() async -> URL? {
        if let switching { return await switching.value }
        let (urls, session) = (urls, session)
        let task = Task { await HostSelection.firstReachable(urls) { await Self.isAlive($0, session) } }
        switching = task
        let url = await task.value
        switching = nil
        if let url, url != connection.baseURL {
            connection.baseURL = url
            onSwitch?(connection)
        }
        return url
    }

    private static func isAlive(_ url: URL, _ session: URLSession) async -> Bool {
        var r = URLRequest(url: Connection(baseURL: url, token: nil).url("/health"))
        r.timeoutInterval = 4
        guard let (data, response) = try? await session.data(for: r) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200 && isHealthy(data)
    }

    /// `/api/health` answers `{"ok":true}`; other servers may answer 200 with a web page.
    static func isHealthy(_ data: Data) -> Bool {
        struct Health: Decodable { var ok: Bool }
        return (try? JSONDecoder().decode(Health.self, from: data))?.ok == true
    }

    /// Checks an address and measures how long it takes to answer.
    public static func probe(_ url: URL, token: String? = nil, timeout: TimeInterval = 6,
                             configuration: URLSessionConfiguration = APIClient.configuration()) async throws -> ServerProbe {
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let connection = Connection(baseURL: url, token: token)
        func fetch(_ path: String) async throws -> (Data, Int) {
            var r = connection.request(connection.url(path))
            r.timeoutInterval = timeout
            do {
                let (data, response) = try await session.data(for: r)
                return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            } catch { throw APIError.from(error) }
        }
        let clock = ContinuousClock()
        var health = (Data(), 0)
        // The first request pays for opening the connection; the second one shows the latency.
        _ = try await fetch("/health")
        let time = try await clock.measure { health = try await fetch("/health") }
        guard health.1 == 200, isHealthy(health.0) else { throw APIError.notAMediaServer }
        guard let status = try? ServerJSON.decode(AuthStatus.self, from: await fetch("/auth/me").0) else {
            throw APIError.notAMediaServer
        }
        var version: String?
        if status.authenticated {
            version = (try? ServerJSON.decode(SystemInfo.self, from: await fetch("/system").0))?.version
        }
        let ms = Double(time.components.seconds) * 1000 + Double(time.components.attoseconds) / 1e15
        return ServerProbe(url: url, latencyMs: max(1, Int(ms.rounded())), authEnabled: status.authEnabled,
                           authenticated: status.authenticated, version: version)
    }

    /// Signs in and returns the session token, which the server only sends as a cookie.
    public static func signIn(_ url: URL, password: String,
                              configuration: URLSessionConfiguration = APIClient.configuration()) async throws -> String {
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var r = URLRequest(url: Connection(baseURL: url, token: nil).url("/auth/login"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(["password": password])
        do {
            let (data, response) = try await session.data(for: r)
            guard let http = response as? HTTPURLResponse else { throw APIError.notAMediaServer }
            guard http.statusCode == 200 else {
                let message = (try? JSONDecoder().decode(Failure.self, from: data))?.error
                throw APIError.server(status: http.statusCode, message: message ?? "Signing in failed (error \(http.statusCode)).")
            }
            guard let token = token(from: http) else { throw APIError.badResponse("no session") }
            return token
        } catch { throw APIError.from(error) }
    }

    static func token(from response: HTTPURLResponse) -> String? {
        guard let url = response.url, let header = response.value(forHTTPHeaderField: "Set-Cookie") else { return nil }
        return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url)
            .first { $0.name == Connection.cookieName }?.value
    }

    // Live events ---------------------------------------------------------------

    /// Scan and file operation progress. Ends with an error when the connection drops.
    public func events() -> AsyncThrowingStream<ServerEvent, Error> {
        var request = connection.request(connection.url("/events"))
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // The server sends a keep-alive every 15 seconds.
        request.timeoutInterval = 60
        let session = session
        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .utility) { [request] in
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    switch (response as? HTTPURLResponse)?.statusCode {
                    case 200: break
                    case 401: throw APIError.unauthorized
                    default: throw APIError.badResponse("events")
                    }
                    var parser = EventStreamParser()
                    for try await byte in bytes {
                        if let text = parser.feed(byte), let event = try? ServerJSON.decode(ServerEvent.self, from: Data(text.utf8)) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: APIError.from(error)) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func signOut() async { _ = try? await once("POST", "/auth/logout", [], nil, type: "", timeout: 5) }
}
