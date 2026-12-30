import CoreModels
import Foundation
import Testing

struct WatchServerTests {
    private let home = URL(string: "http://192.168.1.50:8096")!, away = URL(string: "https://media.example.com")!, other = URL(string: "http://192.168.1.60:8096")!

    /// What the iPhone sent only counts for the same server, because the numbers of the files are its own.
    @Test func knowsTheSameServer() {
        let phone = WatchManifest.Direct(url: home, token: "a", others: [home, away], server: UUID())
        #expect(WatchManifest.Direct(url: away, token: "b", server: UUID()).isSame(as: phone))
        #expect(WatchManifest.Direct(url: other, token: nil, server: phone.server).isSame(as: phone))
        #expect(!WatchManifest.Direct(url: other, token: nil, server: UUID()).isSame(as: phone))
        // Without an identifier in either of them, only the addresses tell.
        let (a, b) = (WatchManifest.Direct(url: other, token: nil), WatchManifest.Direct(url: home, token: nil))
        #expect(a.isSame(as: b) == false)
        #expect(a.isSame(as: a))
        #expect(!phone.isSame(as: nil))
        #expect(phone.urls == [home, away])
    }
}
