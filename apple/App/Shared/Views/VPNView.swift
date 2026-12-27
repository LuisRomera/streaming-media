import DesignSystem
import ServerConfig
import SwiftUI

/// Connects Tailscale and chooses its exit node, through shortcuts that are made once.
struct VPNView: View {
    @State private var isOn = Tailscale.isConnected
    #if !os(tvOS)
    @Environment(\.openURL) private var openURL
    @State private var problem = false
    #endif

    var body: some View {
        List {
            Section {
                LabeledContent("Tailscale") {
                    HStack(spacing: 6) { Circle().fill(isOn ? .green : .gray).frame(width: 8, height: 8); Text(isOn ? "Connected" : "Disconnected") }
                }
                #if !os(tvOS)
                Button(isOn ? "Disconnect" : "Connect", systemImage: "power") { run(.toggle) }
                #endif
            } footer: {
                #if os(tvOS)
                Text("Open Tailscale in this Apple TV to connect it and to choose an exit node. It is in the App Store.")
                #else
                Text("Your server and your devices, in the same private network wherever they are.")
                #endif
            }
            #if !os(tvOS)
            Section {
                Button("Choose Exit Node…", systemImage: "arrow.triangle.branch") { run(.exitNode) }
                Button("Stop Using Exit Node", systemImage: "xmark.circle") { run(.noExitNode) }
            } header: { Text("Exit Node") } footer: { Text("Everything in this device goes out to the Internet through that computer. Your server doesn't need it.") }
            Section {
                ForEach(Tailscale.Shortcut.allCases) { s in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.rawValue).font(.headline).textSelection(.enabled)
                        Text("Action: Tailscale › \(s.action)").font(.footnote).foregroundStyle(.secondary)
                        if s == .exitNode { Text("In its node, choose “Ask Each Time”.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    .padding(.vertical, 2)
                }
                Button("New Shortcut", systemImage: "plus") { open(Tailscale.newShortcut) }
                Link(destination: Tailscale.download) { Label("Get Tailscale", systemImage: "network") }
            } header: { Text("Only the First Time") } footer: {
                Text("Only Tailscale can change its connection, and it lets the Shortcuts app do it. Install Tailscale and sign in, then make these three shortcuts with exactly these names, each with its action. The buttons above use them.")
            }
            #endif
        }
        .navigationTitle("VPN")
        // The system doesn't tell.
        .task { while !Task.isCancelled { isOn = Tailscale.isConnected; try? await Task.sleep(for: .seconds(1)) } }
        #if !os(tvOS)
        .alert("Shortcuts Can't Be Opened", isPresented: $problem) {} message: { Text("Install Apple's Shortcuts app and try again.") }
        #endif
    }

    #if !os(tvOS)
    private func run(_ shortcut: Tailscale.Shortcut) {
        #if os(iOS)
        // Comes back here when it ends.
        open(shortcut.url(returning: URL(string: "streamingmedia://vpn")))
        #else
        open(shortcut.url())
        #endif
    }
    private func open(_ url: URL) { openURL(url) { if !$0 { problem = true } } }
    #endif
}
