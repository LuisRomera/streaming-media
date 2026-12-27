@testable import APIClient
import CoreModels
import Foundation
import Testing

/// Answers requests without a network. Each test uses its own hosts, so they can run in parallel.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, [String: String], Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    static func on(_ host: String, _ handler: @escaping Handler) { lock.withLock { handlers[host] = handler } }

    static var configuration: URLSessionConfiguration {
        let c = APIClient.configuration()
        c.protocolClasses = [StubProtocol.self]
        return c
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let handler = Self.lock.withLock { Self.handlers[request.url?.host() ?? ""] }
        do {
            guard let handler else { throw URLError(.cannotFindHost) }
            let (status, headers, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    @discardableResult func next() -> Int { lock.withLock { n += 1; return n } }
    var value: Int { lock.withLock { n } }
}

struct APIClientTests {
    func client(_ hosts: String..., token: String? = "t0ken", retry: RetryPolicy = .init(baseDelay: .milliseconds(1))) -> APIClient {
        let urls = hosts.map { URL(string: "http://\($0):8096")! }
        return APIClient(connection: Connection(baseURL: urls[0], token: token), alternatives: urls, retry: retry, configuration: StubProtocol.configuration)
    }

    @Test func buildsURLsAndSendsTheSession() async throws {
        StubProtocol.on("urls.test") { r in
            #expect(r.value(forHTTPHeaderField: "Cookie") == "sm_session=t0ken")
            #expect(r.url?.absoluteString == "http://urls.test:8096/api/fs/list?path=/media/A%20%2B%20B%26C")
            return (200, [:], Data(#"{"path":"/media","parent":null,"entries":[]}"#.utf8))
        }
        let listing = try await client("urls.test").load(.files("/media/A + B&C"))
        #expect(listing.entries.isEmpty)
    }

    @Test func neverSendsTheSessionToAnotherHost() {
        let c = Connection(baseURL: URL(string: "http://nas:8096")!, token: "secret")
        #expect(c.request(URL(string: "https://image.example.com/a.jpg")!).value(forHTTPHeaderField: "Cookie") == nil)
        #expect(c.request(URL(string: "http://nas:9999/a.jpg")!).value(forHTTPHeaderField: "Cookie") == nil)
        #expect(c.request(c.artwork("a.webp")).value(forHTTPHeaderField: "Cookie") == "sm_session=secret")
        #expect(c.cookies.first?.value == "secret")
    }

    @Test func translatesServerErrors() async {
        StubProtocol.on("errors.test") { r in
            r.url!.path.hasSuffix("home") ? (401, [:], Data(#"{"error":"Not signed in"}"#.utf8)) : (429, [:], Data(#"{"error":"Too many"}"#.utf8))
        }
        let c = client("errors.test")
        await #expect(throws: APIError.unauthorized) { try await c.load(.home) }
        await #expect(throws: APIError.server(status: 429, message: "Too many")) { try await c.load(.system) }
    }

    @Test func retriesOnlyWhatIsSafe() async throws {
        let gets = Counter(), posts = Counter()
        StubProtocol.on("retry.test") { r in
            if r.httpMethod == "POST" { posts.next(); return (503, [:], Data()) }
            return gets.next() < 3 ? (503, [:], Data()) : (200, [:], Data("[]".utf8))
        }
        let c = client("retry.test")
        #expect(try await c.load(.libraries).isEmpty)
        #expect(gets.value == 3)
        await #expect(throws: APIError.self) { _ = try await c.createPlaylist("x") }
        #expect(posts.value == 1)
    }

    @Test func deletesPhotosAndVideos() async throws {
        StubProtocol.on("delete.test") { r in
            #expect(r.httpMethod == "POST" && r.url?.path == "/api/files/delete")
            return (200, [:], Data(#"{"deleted":[1],"failed":[{"id":2,"error":"Read only"}]}"#.utf8))
        }
        let result = try await client("delete.test").deleteMedia([1, 2])
        #expect(result.deleted == [1] && result.failed.first?.error == "Read only")
        StubProtocol.on("old.test") { _ in (404, [:], Data(#"{"error":"Not found"}"#.utf8)) }
        await #expect(throws: APIError.server(status: 404, message: "Update your server to delete from here.")) { _ = try await client("old.test").deleteMedia([1]) }
    }

    @Test func addsFavoriteSongs() async throws {
        StubProtocol.on("favorites.test") { r in
            #expect(r.url?.path == "/api/music/favorites")
            return (200, [:], Data((r.httpMethod == "POST" ? #"{"ok":true}"# : "[3,1]").utf8))
        }
        let c = client("favorites.test")
        try await c.setFavoriteSongs([3, 1], true)
        #expect(try await c.load(.favoriteSongs) == [3, 1])
    }

    @Test func switchesToTheFallbackAddress() async throws {
        // "home.test" has no handler: it can't be found, as when away from home.
        StubProtocol.on("away.test") { r in
            (200, [:], Data((r.url!.path.hasSuffix("health") ? #"{"ok":true}"# : "[]").utf8))
        }
        let c = client("home.test", "away.test")
        let changes = Counter()
        await c.onConnectionChange { _ in changes.next() }
        #expect(try await c.load(.playlists).isEmpty)
        #expect(await c.connection.baseURL.host() == "away.test")
        #expect(changes.value == 1)
    }

    @Test func reportsBeingOffline() async {
        await #expect(throws: APIError.offline) { try await client("nowhere.test").load(.home) }
    }

    @Test func probesHealthLatencyAndSession() async throws {
        StubProtocol.on("probe.test") { r in
            let signedIn = r.value(forHTTPHeaderField: "Cookie") != nil
            return switch r.url!.lastPathComponent {
            case "health": (200, [:], Data(#"{"ok":true}"#.utf8))
            case "me": (200, [:], Data(#"{"authenticated":\#(signedIn),"auth_enabled":true}"#.utf8))
            case "system": (200, [:], Data(#"{"version":"1.2.3","tmdb":false,"music_metadata":true,"ffmpeg":true,"auth_enabled":true,"watch_errors":[],"counts":{"movies":1,"shows":0,"documentaries":0,"tracks":0,"photos":0,"bytes":0}}"#.utf8))
            default: (404, [:], Data())
            }
        }
        let url = URL(string: "http://probe.test")!
        let out = try await APIClient.probe(url, configuration: StubProtocol.configuration)
        #expect(out.authEnabled && !out.authenticated && out.version == nil && out.latencyMs >= 1)
        let signedIn = try await APIClient.probe(url, token: "x", configuration: StubProtocol.configuration)
        #expect(signedIn.authenticated && signedIn.version == "1.2.3")
    }

    @Test func recognisesOtherServers() async {
        // Routers answer everything with a page.
        StubProtocol.on("router.test") { _ in (200, ["Content-Type": "text/html"], Data("<html>Router</html>".utf8)) }
        await #expect(throws: APIError.notAMediaServer) {
            try await APIClient.probe(URL(string: "http://router.test")!, configuration: StubProtocol.configuration)
        }
        #expect(!APIClient.isHealthy(Data(#"{"ok":false}"#.utf8)))
    }

    @Test func readsTheSessionFromTheCookie() async throws {
        StubProtocol.on("login.test") { r in
            (200, ["Set-Cookie": "sm_session=abc123; Path=/; HttpOnly; SameSite=Lax; Max-Age=2592000"], Data(#"{"ok":true}"#.utf8))
        }
        #expect(try await APIClient.signIn(URL(string: "http://login.test")!, password: "p", configuration: StubProtocol.configuration) == "abc123")
        StubProtocol.on("wrong.test") { _ in (403, [:], Data(#"{"error":"Wrong password"}"#.utf8)) }
        await #expect(throws: APIError.server(status: 403, message: "Wrong password")) {
            try await APIClient.signIn(URL(string: "http://wrong.test")!, password: "p", configuration: StubProtocol.configuration)
        }
    }

    @Test func parsesEventStreams() {
        var parser = EventStreamParser()
        var events: [String] = []
        for byte in Data(": keep-alive\n\ndata: {\"a\":1}\n\ndata:one\r\ndata: two\r\n\r\nid: 5\n\nevent: x\ndata: ñ\n\n".utf8) {
            if let e = parser.feed(byte) { events.append(e) }
        }
        #expect(events == [#"{"a":1}"#, "one\ntwo", "ñ"])
    }

    @Test func resourceKeysAreStable() {
        #expect(Resource<Home>.home.key == "/home")
        #expect(Resource.titles(.movies, sort: .year, genre: "Drama").key == "/titles?category=movies&genre=Drama&limit=60&sort=year")
    }

    @Test func asksWhereUploadsGo() async throws {
        StubProtocol.on("uploads.test") { r in
            if r.url?.path() == "/api/uploads/places" {
                return (200, [:], Data(#"[{"library_id":3,"library":"TV","kind":"shows","folder":"/media/tv","name":"tv","writable":true,"free":null}]"#.utf8))
            }
            return (200, [:], Data(#"{"files":[{"name":"a.s01e02.mkv","media":"video","path":"a/Season 01/a - S01E02.mkv","title":"a","year":null,"season":1,"episode":"2","episodic":true,"follows":null,"exists":false,"error":null,"note":null}]}"#.utf8))
        }
        let c = client("uploads.test")
        let place = try #require(try await c.uploadPlaces().first)
        #expect(place.label == "TV · tv" && place.libraryId == 3)
        let plan = try await c.planUploads([.init(name: "a.s01e02.mkv", size: 1)], to: place, sub: "")
        #expect(plan.first?.details == UploadDetails(title: "a", season: 1, episode: "2"))
        await #expect(throws: APIError.self) { try await c.planUploads([], to: place, sub: "") }
    }
}
