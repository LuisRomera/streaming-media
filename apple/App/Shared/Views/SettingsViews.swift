import APIClient
import CoreModels
import DesignSystem
import ServerConfig
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("autoplayNextEpisode") private var autoplayNext = true
    @AppStorage("appearance") private var appearance = Appearance.dark
    @State private var system = Loader<SystemInfo>()
    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.servers) {
                    HStack(spacing: 14) {
                        Image(systemName: "server.rack").font(.title2).foregroundStyle(Theme.accent).frame(width: 36)
                        VStack(alignment: .leading, spacing: 2) { Text(app.servers.active?.name ?? "No Server").font(.headline); StatusLabel() }
                    }
                }
            }
            Section { NavigationLink(value: Route.vpn) { TileLabel("VPN", "network.badge.shield.half.filled", .indigo) } }
            #if !os(tvOS)
            OfflineRow()
            #endif
            #if os(iOS)
            Section { NavigationLink(value: Route.photoBackup) { LabeledContent { Text(app.backup.summary) } label: { TileLabel("Photo Backup", "arrow.up", .blue) } } }
            #endif
            Section { NavigationLink(value: Route.storage) { TileLabel("Storage", "internaldrive.fill", .gray) }; NavigationLink(value: Route.libraries) { TileLabel("Libraries", "books.vertical.fill", .orange) } }
            Section("Playback") {
                Toggle("Play Next Episode Automatically", isOn: $autoplayNext)
                Toggle("AutoPlay Similar Music", isOn: Binding { app.audio.autoplay } set: { app.audio.autoplay = $0 })
            }
            #if !os(tvOS)
            Section("Appearance") { Picker("Theme", selection: $appearance) { ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) } } }
            #endif
            Section("About") {
                LabeledContent("App", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                if let s = system.value {
                    LabeledContent("Server", value: s.version)
                    LabeledContent("Library", value: "\(Formatting.count(s.counts.movies, "movie")), \(Formatting.count(s.counts.tracks, "song")), \(Formatting.count(s.counts.photos, "photo"))")
                }
                if app.pendingChanges > 0 { LabeledContent("Waiting to Sync", value: "\(app.pendingChanges)") }
            }
        }
        .navigationTitle("Settings")
        .task(id: app.revision) { await system.load(.system, app) }
    }
}

struct StatusLabel: View {
    @Environment(AppModel.self) private var app
    private var status: (String, Color) {
        if app.offlineMode { return ("Offline Mode", .orange) }
        switch app.reach {
        case .online: return ("Connected · \(app.connection?.baseURL.host() ?? "")", .green)
        case .offline: return ("Not reachable", .orange)
        case .unknown: return ("Connecting…", .gray)
        }
    }
    var body: some View {
        let (text, color) = status
        HStack(spacing: 6) { Circle().fill(color).frame(width: 8, height: 8); Text(text) }.font(.footnote).foregroundStyle(.secondary)
    }
}

struct ServersView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var editing: ServerProfile?
    @State private var removing: ServerProfile?
    var body: some View {
        List {
            Section {
                ForEach(app.servers.profiles) { p in
                    Button { app.select(server: p.id); nav.reset() } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.headline)
                                Text(p.baseURL.absoluteString).font(.footnote).foregroundStyle(.secondary)
                                if let f = p.fallbackURL { Text("Away: \(f.absoluteString)").font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if let ms = p.latencyMs { Text("\(ms) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                            if p.id == app.servers.active?.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel("Active") }
                        }
                        .contentShape(.rect)
                    }
                    #if !os(tvOS)
                    .buttonStyle(.touch)
                    .swipeActions { Button("Remove", systemImage: "trash") { removing = p }.tint(.red); Button("Edit", systemImage: "pencil") { editing = p } }
                    #endif
                    .contextMenu { Button("Edit…", systemImage: "pencil") { editing = p }; Button("Remove…", systemImage: "trash", role: .destructive) { removing = p } }
                }
                Button("Add Server…", systemImage: "plus") { nav.sheet = .server(new: true) }
            } footer: { Text("Your session is kept in the Keychain of this device.") }
            Section { Button("Sign Out", role: .destructive) { app.signOut() } }
        }
        .navigationTitle("Servers")
        .sheet(item: $editing) { p in NavigationStack { ServerForm(existing: p) } }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { p in
            Button("Remove Server", role: .destructive) { Task { await app.remove(server: p.id) } }
        } message: { _ in Text("Its downloads on this device are deleted too. Nothing changes on the server.") }
    }
}

/// Address, connection test and password.
struct ServerForm: View {
    var existing: ServerProfile?
    var isFirst = false
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var fallback = ""
    @State private var password = ""
    @State private var probe: ServerProbe?
    @State private var fallbackProbe: ServerProbe?
    @State private var error: String?
    @State private var isBusy = false
    @State private var discovery = ServerDiscovery { url in (try? await APIClient.probe(url, timeout: 3)) != nil }

    var body: some View {
        Form {
            if isFirst {
                VStack(spacing: 10) {
                    BrandMark(height: 64).padding(.bottom, 10)
                    Text("Connect to Your Server").font(.title.weight(.bold))
                    Text("Enter the address of your media server, the same one you open in the browser.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12).plainRow()
            }
            Section {
                field("Address", "192.168.1.50:8096", $address)
                field("Away from home (optional)", "100.101.102.103:8096", $fallback)
                TextField("Name", text: $name, prompt: Text("Home"))
                #if !os(tvOS)
                NavigationLink { VPNView() } label: { Label("Connect Tailscale", systemImage: "network") }
                #endif
            } footer: { Text("The second address is used when the first one can't be reached. With Tailscale in the server and in this device, write the one that it gives to the server. Sign in to Tailscale with Google, Apple, Microsoft or GitHub, with the same account in both.") }
            if existing == nil, !discovery.servers.isEmpty {
                Section("Found on Your Network") { ForEach(discovery.servers) { s in Button { address = s.url.absoluteString; if name.isEmpty { name = s.name }; Task { await test() } } label: { LabeledContent(s.name, value: s.url.absoluteString) } } }
            }
            Section {
                Button { Task { await test() } } label: {
                    HStack { Text("Test Connection"); Spacer(); if isBusy { ProgressView().controlSize(.small) } }
                }
                .disabled(address.isEmpty || isBusy)
                if let probe { result(probe) }
                if let fallbackProbe { result(fallbackProbe) }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.footnote) }
            }
            if let probe, probe.authEnabled, !probe.authenticated {
                Section { SecureField("Password", text: $password).textContentType(.password).onSubmit { Task { await save() } } } footer: { Text("The password of your server. It isn't stored; only the session it opens is, in the Keychain.") }
            }
            if let probe {
                Button { Task { await save() } } label: { Text(existing == nil ? "Connect" : "Save").frame(maxWidth: .infinity) }
                    .buttonStyle(.prominentPill).frame(maxWidth: .infinity).disabled(isBusy || (probe.authEnabled && !probe.authenticated && password.isEmpty)).plainRow()
            }
        }
        .formStyle(.grouped)
        #if !os(tvOS)
        .scrollContentBackground(isFirst ? .hidden : .automatic)
        #endif
        .background { if isFirst { TopLight(.brand) } }
        .navigationTitle(isFirst ? "" : existing == nil ? "Add Server" : "Edit Server").inlineTitle()
        .toolbar { if !isFirst { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } } }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 440)
        #endif
        .onChange(of: address) { probe = nil; error = nil }
        .onChange(of: fallback) { fallbackProbe = nil }
        .onAppear {
            if let existing {
                name = existing.name
                address = existing.baseURL.absoluteString
                fallback = existing.fallbackURL?.absoluteString ?? ""
            } else { discovery.start() }
        }
        .onDisappear { discovery.stop() }
    }
    private func field(_ title: String, _ prompt: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text(prompt)).autocorrectionDisabled().onSubmit { Task { await test() } }
            #if !os(macOS)
            .textInputAutocapitalization(.never).keyboardType(.URL)
            #endif
    }
    private func result(_ p: ServerProbe) -> some View {
        Label {
            VStack(alignment: .leading) {
                Text(p.url.absoluteString)
                Text(["\(p.latencyMs) ms", p.version.map { "version \($0)" }, p.authEnabled ? "password required" : "no password"].compactMap(\.self).joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
    }

    /// Checks both addresses before anything is saved.
    private func test() async {
        isBusy = true
        defer { isBusy = false }
        (probe, fallbackProbe, error) = (nil, nil, nil)
        do {
            let token = existing.flatMap { app.servers.token(for: $0.id) }
            probe = try await first(ServerAddress.candidates(address), token)
            if !fallback.trimmingCharacters(in: .whitespaces).isEmpty {
                do { fallbackProbe = try await first(ServerAddress.candidates(fallback), token) } catch is ServerAddress.Failure { throw ServerAddress.Failure.invalid } catch {
                    // It may only work from outside, so this doesn't prevent saving.
                    self.error = "The address for away from home doesn't answer from here: \(error.localizedDescription)"
                }
            }
        } catch { self.error = error.localizedDescription }
    }
    private func first(_ urls: [URL], _ token: String?) async throws -> ServerProbe {
        var failure: (any Error)?
        for url in urls {
            do {
                // The session is only sent to addresses that were already in use.
                let known = existing?.urls.contains(url) == true
                return try await APIClient.probe(url, token: known ? token : nil)
            } catch { failure = failure ?? error }
        }
        throw failure ?? APIError.offline
    }
    private func save() async {
        guard let probe else { return }
        isBusy = true
        defer { isBusy = false }
        error = nil
        do {
            let token = probe.authEnabled && !probe.authenticated ? try await APIClient.signIn(probe.url, password: password) : nil
            let clean = name.trimmingCharacters(in: .whitespaces)
            var profile = existing ?? ServerProfile(name: "", baseURL: probe.url)
            profile.name = clean.isEmpty ? probe.url.host() ?? "Server" : clean
            profile.baseURL = probe.url
            profile.fallbackURL = fallback.trimmingCharacters(in: .whitespaces).isEmpty ? nil : try fallbackProbe?.url ?? ServerAddress.normalize(fallback)
            profile.lastVerified = .now
            profile.latencyMs = probe.latencyMs
            profile.version = probe.version
            app.servers.save(profile, token: token)
            if existing == nil { app.servers.select(profile.id) }
            app.connect()
            nav.reset()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct SignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var password = ""
    @State private var error: String?
    @State private var isBusy = false
    var body: some View {
        VStack(spacing: 18) {
            BrandMark(height: 64).padding(.bottom, 14)
            Text(app.servers.active?.name ?? "").font(.title.weight(.bold))
            Text(app.connection?.baseURL.absoluteString ?? "").foregroundStyle(.secondary)
            SecureField("Password", text: $password).textContentType(.password).onSubmit { signIn() }
                #if !os(tvOS)
                .textFieldStyle(.roundedBorder)
                #endif
            if let error { Text(error).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center) }
            Button(action: signIn) { Text("Sign In").frame(maxWidth: .infinity) }.buttonStyle(.prominentPill).disabled(password.isEmpty || isBusy)
            Menu("Use Another Server") {
                ForEach(app.servers.profiles.filter { $0.id != app.servers.active?.id }) { p in Button(p.name) { app.select(server: p.id) } }
                Button("Add Server…") { nav.sheet = .server(new: true) }
                if let active = app.servers.active { Button("Remove “\(active.name)”", role: .destructive) { Task { await app.remove(server: active.id) } } }
            }
            .fixedSize()
        }
        .frame(maxWidth: 360).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background { TopLight(.brand) }
    }
    private func signIn() {
        guard let url = app.connection?.baseURL, !password.isEmpty else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do { app.signedIn(token: try await APIClient.signIn(url, password: password)) } catch { self.error = error.localizedDescription }
        }
    }
}

struct LibrariesView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        ResourceView(.libraries) { libraries, _ in
            List(libraries) { lib in
                let job = app.jobs[lib.id] ?? lib.job
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lib.name).font(.headline)
                            Text("\(Formatting.count(lib.files, "file")) · \(Formatting.bytes(lib.bytes))\(lib.errors > 0 ? " · \(Formatting.count(lib.errors, "error"))" : "")").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if job?.isRunning == true { Button("Cancel") { Task { await app.attempt { try await $0.cancelScan(lib.id) } } } } else {
                            Menu("Scan", systemImage: "arrow.triangle.2.circlepath") {
                                Button("Look for Changes") { scan(lib, .scan) }
                                Button("Refresh Metadata") { scan(lib, .metadata) }
                                Button("Rebuild Thumbnails") { scan(lib, .thumbnails) }
                            }
                            .labelStyle(.iconOnly).fixedSize()
                        }
                    }
                    .buttonStyle(.borderless)
                    if let job, job.isRunning || app.jobs[lib.id] != nil {
                        ProgressView(value: job.isRunning ? job.fraction : 1).tint(Theme.accent)
                        Text(job.isRunning ? "\(job.phase.capitalized) · \(job.done) of \(job.total)\(job.current.isEmpty ? "" : " · \(job.current)")" : job.message ?? job.status.capitalized)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.vertical, 4)
            }
            .overlay { if libraries.isEmpty { ContentUnavailableView("No Libraries", systemImage: "books.vertical", description: Text("Add them from the web page of your server.")) } }
        }
        .navigationTitle("Libraries")
    }
    private func scan(_ lib: Library, _ mode: ScanMode) { Task { await app.attempt("Scanning \(lib.name)") { try await $0.scan(lib.id, mode) } } }
}
