import CoreModels
import DesignSystem
import Photos
import SwiftUI

struct PhotoBackupView: View {
    @Environment(AppModel.self) private var app
    @State private var libraries = Loader<[Library]>()
    @State private var subfolder = ""
    @State private var asksToForget = false
    @Environment(\.openURL) private var openURL

    private var folders: [String] { (libraries.value ?? []).filter { $0.kind == "photos" }.flatMap(\.folders) }

    var body: some View {
        @Bindable var backup = app.backup
        List {
            Section {
                Toggle("Back Up Photos", isOn: Binding { backup.settings.isOn } set: { turn($0) })
                    .disabled(!backup.settings.isOn && folders.isEmpty)
            } footer: {
                if libraries.value != nil, folders.isEmpty { Text("Add a photo library to the server first, in Libraries.") } else {
                    Text("Copies the photos and videos of this \(UIDevice.current.model) to your server. Deleting them here doesn't delete them there, or the other way around.")
                }
            }
            if backup.settings.isOn {
                if !backup.hasAccess || backup.access == .limited { access(backup) }
                if backup.hasAccess { status(backup) }
                Section {
                    Picker("Save In", selection: $backup.settings.folder) {
                        if backup.settings.folder == nil { Text("Choose").tag(String?.none) }
                        ForEach(options(backup), id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    LabeledContent("Folder") {
                        TextField("Folder", text: $subfolder).multilineTextAlignment(.trailing).autocorrectionDisabled().submitLabel(.done).onSubmit(commit)
                    }
                    Toggle("Include Videos", isOn: $backup.settings.videos)
                    Toggle("Wi-Fi Only", isOn: $backup.settings.wifiOnly)
                } footer: { Text("Sorted in folders by year and month. If you change the place, photos already copied stay where they are.") }
                if !backup.failures.isEmpty {
                    Section("Could Not Be Copied") {
                        ForEach(backup.failures.prefix(50)) { f in
                            VStack(alignment: .leading, spacing: 2) { Text(f.name); Text(f.reason).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                Section {
                    Button("Check All Photos Again") { asksToForget = true }.disabled(!backup.hasAccess || backup.settings.folder == nil)
                } footer: { Text("Copies again the ones that are no longer on the server.") }
            }
        }
        .navigationTitle("Photo Backup")
        .task(id: app.revision) { await libraries.load(.libraries, app) }
        .onAppear { subfolder = backup.settings.subfolder }
        .onDisappear(perform: commit)
        .confirmationDialog("Check all photos again?", isPresented: $asksToForget, titleVisibility: .visible) {
            Button("Check Again") { backup.forget() }
        } message: { Text("Photos you deleted from the server on purpose will be copied again.") }
    }

    private func options(_ backup: PhotoBackupModel) -> [String] {
        // The chosen one stays visible while the list loads or if it was removed.
        folders + (backup.settings.folder.map { folders.contains($0) ? [] : [$0] } ?? [])
    }
    private func turn(_ on: Bool) {
        var s = app.backup.settings
        s.isOn = on
        if on, s.folder == nil { s.folder = folders.first }
        app.backup.settings = s
        if on, app.backup.access == .notDetermined { Task { await app.backup.requestAccess() } }
    }
    private func commit() {
        let name = subfolder.trimmingCharacters(in: .whitespaces)
        if name != app.backup.settings.subfolder { app.backup.settings.subfolder = name }
    }

    @ViewBuilder private func access(_ backup: PhotoBackupModel) -> some View {
        Section {
            if backup.access == .notDetermined { Button("Allow Access to Photos") { Task { await backup.requestAccess() } } } else {
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            }
        } footer: {
            Text(backup.access == .limited ? "Only the photos you selected can be copied. Choose Full Access to copy all of them." : "The app needs access to your photos to copy them.")
        }
    }

    private func status(_ backup: PhotoBackupModel) -> some View {
        Section {
            switch backup.state {
            case .checking: HStack(spacing: 10) { ProgressView(); Text("Looking for new photos…") }
            case .sending:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Copied \(backup.saved.formatted()) of \(backup.total.formatted())").monospacedDigit()
                    ProgressView(value: Double(backup.saved) + (backup.current?.progress ?? 0), total: Double(max(1, backup.total)))
                    if let c = backup.current { Text(c.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
            case .waiting(let reason): Label(reason, systemImage: "pause.circle").foregroundStyle(.secondary)
            case .failed(let reason):
                VStack(alignment: .leading, spacing: 2) { Text("Stopped").foregroundStyle(.red); Text(reason).font(.footnote).foregroundStyle(.secondary) }
            case .idle:
                if let date = backup.lastFinished {
                    Label("Up to date · \(date.formatted(.relative(presentation: .named)))", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else { Text("Not copied yet").foregroundStyle(.secondary) }
            }
            if !backup.isWorking { Button("Back Up Now") { backup.wake() }.disabled(backup.settings.folder == nil) }
        } footer: { Text("Keep the app open the first time: it goes much faster. Later, iOS also copies new photos in the background now and then, usually while charging.") }
    }
}
