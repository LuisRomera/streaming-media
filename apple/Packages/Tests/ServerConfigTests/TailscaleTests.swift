import Foundation
import ServerConfig
import Testing

struct TailscaleTests {
    @Test(arguments: [("100.101.102.103", "utun4", true), ("100.64.0.1", "utun0", true), ("100.127.9.9", "utun0", true),
                      ("100.128.0.1", "utun0", false), ("100.101.102.103", "pdp_ip0", false), ("10.8.0.2", "utun3", false), ("fd7a::1", "utun3", false)])
    func knowsItsAddresses(_ address: String, _ interface: String, _ expected: Bool) {
        #expect(Tailscale.owns(address: address, interface: interface) == expected)
    }

    @Test func runsShortcuts() {
        #expect(Tailscale.Shortcut.exitNode.url().absoluteString == "shortcuts://run-shortcut?name=Tailscale%20Exit%20Node")
        #expect(Tailscale.Shortcut.toggle.url(returning: URL(string: "streamingmedia://vpn")!).absoluteString
            == "shortcuts://x-callback-url/run-shortcut?name=Tailscale%20On%20Off&x-success=streamingmedia://vpn&x-cancel=streamingmedia://vpn")
    }
}
