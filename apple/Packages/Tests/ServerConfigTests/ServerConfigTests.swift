import Foundation
import ServerConfig
import Testing

struct AddressTests {
    @Test(arguments: [
        ("192.168.1.50", "http://192.168.1.50"),
        ("  192.168.1.50:8096/ ", "http://192.168.1.50:8096"),
        ("macbook.local:8096", "http://macbook.local:8096"),
        ("HTTP://MacBook.Local:8096//", "http://macbook.local:8096"),
        ("nas", "http://nas"),
        ("media.example.com", "https://media.example.com"),
        ("http://media.example.com", "http://media.example.com"),
        ("https://media.example.com:443/", "https://media.example.com"),
        ("https://example.com/media/?x=1#top", "https://example.com/media"),
        ("http://10.0.0.2:8096/api/", "http://10.0.0.2:8096"),
        ("[fd00::1]:8096", "http://[fd00::1]:8096"),
        ("fd00::1", "http://[fd00::1]"),
        ("http://[2001:DB8::1]:8096", "http://[2001:db8::1]:8096"),
        ("2001:db8::1", "https://[2001:db8::1]"),
    ])
    func normalizes(_ input: String, _ expected: String) throws {
        #expect(try ServerAddress.normalize(input).absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "ftp://nas", "http://", "my server", "user:secret@nas", "300.1.1.1", "192.168.1", "nas:99999", "nas:", "http://nas:abc"])
    func rejects(_ input: String) { #expect(throws: ServerAddress.Failure.self) { try ServerAddress.normalize(input) } }

    @Test func triesTheDefaultPortOnLocalHosts() throws {
        #expect(try ServerAddress.candidates("192.168.1.50").map(\.absoluteString) == ["http://192.168.1.50:8096", "http://192.168.1.50"])
        #expect(try ServerAddress.candidates("192.168.1.50:80").count == 2)
        #expect(try ServerAddress.candidates("nas:9000").map(\.absoluteString) == ["http://nas:9000"])
        #expect(try ServerAddress.candidates("mac.tail1.ts.net").map(\.absoluteString) == ["http://mac.tail1.ts.net:8096", "http://mac.tail1.ts.net", "https://mac.tail1.ts.net"])
        #expect(try ServerAddress.candidates("media.example.com").map(\.absoluteString) == ["https://media.example.com"])
    }
}

struct HostSelectionTests {
    let local = URL(string: "http://nas:8096")!, remote = URL(string: "https://media.example.com")!

    @Test func prefersTheFirstAddress() async {
        let url = await HostSelection.firstReachable([local, remote]) { [local] url in
            // The remote one answers earlier, but within the grace period.
            if url == local { try? await Task.sleep(for: .milliseconds(80)) }
            return true
        }
        #expect(url == local)
    }
    @Test func fallsBackWhenTheFirstFails() async {
        let url = await HostSelection.firstReachable([local, remote]) { [remote] url in url == remote }
        #expect(url == remote)
    }
    @Test func doesNotWaitForADeadAddress() async {
        let clock = ContinuousClock()
        var url: URL?
        let time = await clock.measure {
            url = await HostSelection.firstReachable([local, remote], grace: .milliseconds(50)) { [local] u in
                guard u == local else { return true }
                try? await Task.sleep(for: .seconds(20))
                return false
            }
        }
        #expect(url == remote && time < .seconds(5))
    }
    @Test func reportsWhenNothingAnswers() async {
        let none = await HostSelection.firstReachable([local, remote]) { _ in false }
        let empty = await HostSelection.firstReachable([]) { _ in true }
        let only = await HostSelection.firstReachable([local]) { _ in true }
        #expect(none == nil && empty == nil && only == local)
    }
}

@MainActor struct ServerStoreTests {
    let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!

    @Test func remembersServersButNeverTokensInDefaults() throws {
        let tokens = MemoryTokenStore()
        let store = ServerStore(defaults: defaults, tokens: tokens)
        #expect(store.active == nil)
        let home = ServerProfile(name: "Home", baseURL: URL(string: "http://nas:8096")!, fallbackURL: URL(string: "https://media.example.com"))
        let away = ServerProfile(name: "Away", baseURL: URL(string: "https://media.example.com")!)
        store.save(home, token: "very-secret-token")
        store.save(away)
        store.select(away.id)

        let again = ServerStore(defaults: defaults, tokens: tokens)
        #expect(again.profiles == [home, away] && again.active == away)
        #expect(again.token(for: home.id) == "very-secret-token")
        #expect(!"\(defaults.dictionaryRepresentation())".contains("very-secret-token"))
        let saved = try #require(defaults.data(forKey: "servers"))
        #expect(!String(decoding: saved, as: UTF8.self).contains("very-secret-token"))

        // Saving without a token keeps the session.
        store.save(home)
        #expect(store.token(for: home.id) == "very-secret-token")
        store.remove(away.id)
        #expect(store.active == home)
        store.remove(home.id)
        #expect(store.active == nil && tokens.token(for: home.id) == nil)
    }
}
