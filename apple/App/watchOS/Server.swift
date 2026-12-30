import APIClient
import CoreModels
import DesignSystem
import ServerConfig
import SwiftUI

/// The server in use, which the iPhone gives or is written here.
struct WatchServer: View {
    @Environment(WatchModel.self) private var model
    @State private var confirms = false
    var body: some View {
        List {
            if let url = model.address {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.host() ?? url.absoluteString).font(.headline).lineLimit(2).minimumScaleFactor(0.7)
                        Text(model.own == nil ? "Given by the iPhone" : "Set on this watch").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let check = model.check { Text(check).font(.caption2).foregroundStyle(.secondary) }
                }
            }
            NavigationLink { WatchServerForm() } label: { Label(model.own == nil ? "Connect without iPhone" : "Change Server", systemImage: "server.rack") }
            if model.own != nil {
                Button(model.manifest.direct == nil ? "Sign Out" : "Use the iPhone's Server", role: .destructive) { confirms = true }
            }
        }
        .navigationTitle("Server")
        .task { await model.checkServer() }
        .confirmationDialog("Forget the server set on this watch?", isPresented: $confirms) { Button("Forget", role: .destructive) { model.forgetServer() } }
    }
}

/// Address and password, so that the watch needs no iPhone.
struct WatchServerForm: View {
    @Environment(WatchModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var password = ""
    @State private var probe: ServerProbe?
    @State private var error: String?
    @State private var isBusy = false
    var body: some View {
        Form {
            Section {
                TextField("192.168.1.50:8096", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.URL)
            } header: { Text("Address") }
            if probe != nil {
                Section { SecureField("Password", text: $password).textContentType(.password) } footer: { Text("The one of your server.") }
            }
            if let error { Text(error).font(.caption2).foregroundStyle(.orange).listRowBackground(Color.clear) }
            Button { Task { await connect() } } label: {
                Text(probe == nil ? "Connect" : "Sign In").frame(maxWidth: .infinity).opacity(isBusy ? 0 : 1).overlay { if isBusy { ProgressView() } }
            }
            .foregroundStyle(Theme.accent).disabled(isBusy || (probe == nil ? address : password).isEmpty)
        }
        .navigationTitle("Server")
        .onAppear { if address.isEmpty { address = model.address.map { $0.absoluteString.replacingOccurrences(of: "http://", with: "") } ?? "" } }
        .onChange(of: address) { (probe, error) = (nil, nil) }
    }
    private func connect() async {
        isBusy = true
        defer { isBusy = false }
        error = nil
        do {
            let found = if let probe { probe } else { try await search() }
            if found.authEnabled, password.isEmpty { return probe = found }
            let token = found.authEnabled ? try await APIClient.signIn(found.url, password: password) : nil
            model.use(server: found.url, token: token)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
    private func search() async throws -> ServerProbe {
        var failure: (any Error)?
        for url in try ServerAddress.candidates(address) {
            do { return try await APIClient.probe(url, timeout: 10, configuration: WatchModel.network) } catch { failure = failure ?? error }
        }
        throw failure ?? APIError.offline
    }
}
