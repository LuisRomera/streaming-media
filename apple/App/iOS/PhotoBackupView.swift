import CoreModels
import DesignSystem
import Photos
import SwiftUI

struct PhotoBackupView: View {
    @Environment(AppModel.self) private var app
    @State private var libraries = Loader<[Library]>()
    @State private var isChoosing = false
    /// The backup was turned on without a folder.
    @State private var startsAfterChoosing = false
    @State private var asksToForget = false
    @Environment(\.openURL) private var openURL

    private var folders: [String] { (libraries.value ?? []).filter { $0.kind == "photos" }.flatMap(\.folders) }

    var body: some View {
        @Bindable var backup = app.backup
        List {
            Section {
                Button { isChoosing = true } label: {
                    LabeledContent {
                        Text(backup.settings.folder ?? "Choose").lineLimit(1).truncationMode(.head)
                        Image(systemName: "folder")
                    } label: { Text("Folder").foregroundStyle(Color.primary) }
                }
                Toggle("Year and Month Folders", isOn: $backup.settings.byMonth)
            } header: { Text("Save In") } footer: { Text(place(backup)) }
            Section {
                Toggle("Back Up Photos", isOn: Binding { backup.settings.isOn && backup.settings.folder != nil } set: { turn($0) })
            } footer: {
                Text("Copies the photos and videos of this \(UIDevice.current.model) to that folder. Deleting them here doesn't delete them there, or the other way around.")
            }
            if backup.settings.isOn, backup.settings.folder != nil {
                if !backup.hasAccess || backup.access == .limited { access(backup) }
                if backup.hasAccess { status(backup) }
            }
            Section {
                Toggle("Replace Existing Photos", isOn: $backup.settings.replacesExisting)
            } footer: {
                Text(backup.settings.replacesExisting
                    ? "A photo in that folder with the same name is replaced, even if another device put it there. Photos you edit here are sent again. Two different photos of this \(UIDevice.current.model) with the same name are both kept."
                    : "Photos that are already in that folder are skipped, and later edits aren't sent. A different photo with the same name is copied with a number.")
            }
            Section {
                Toggle("Include Videos", isOn: $backup.settings.videos)
                Toggle("Include the Motion of Live Photos", isOn: $backup.settings.motion)
                Toggle("Wi-Fi Only", isOn: $backup.settings.wifiOnly)
            }
            if backup.settings.isOn, backup.settings.folder != nil {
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
        .sheet(isPresented: $isChoosing, onDismiss: { startsAfterChoosing = false }) {
            FolderPicker(title: "Folder for Your Photos", action: "Save") { folder in
                var s = backup.settings
                s.folder = folder
                if startsAfterChoosing { s.isOn = true }
                backup.settings = s
                if s.isOn { askForAccess() }
            }
        }
        .confirmationDialog("Check all photos again?", isPresented: $asksToForget, titleVisibility: .visible) {
            Button("Check Again") { backup.forget() }
        } message: { Text("Photos you deleted from the server on purpose will be copied again.") }
    }

    private func place(_ backup: PhotoBackupModel) -> String {
        guard let path = backup.settings.folder else { return "Choose first the folder of the server for your photos. Nothing is copied until then." }
        var text = backup.settings.byMonth ? "Photos go to folders like \(path.split(separator: "/").last ?? "")/2026/12." : "All photos go to the same folder."
        if libraries.value != nil, !folders.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            text += " This folder isn't in a photo library, so they won't appear in Photos."
        }
        return text + " Photos already copied stay where they are."
    }
    private func turn(_ on: Bool) {
        guard !on || app.backup.settings.folder != nil else {
            startsAfterChoosing = true
            isChoosing = true
            return
        }
        app.backup.settings.isOn = on
        if on { askForAccess() }
    }
    private func askForAccess() { if app.backup.access == .notDetermined { Task { await app.backup.requestAccess() } } }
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
