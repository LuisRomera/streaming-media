#if !os(tvOS)
import APIClient
import CoreModels
import DesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// File manager of the folders the server shares.
struct FilesView: View {
    let path: String?
    var body: some View {
        if let path { FolderView(path: path) } else {
            ResourceView(.fileRoots) { roots, _ in
                List(roots) { root in
                    NavigationLink(value: Route.files(path: root.path)) {
                        HStack(spacing: 14) {
                            Image(systemName: root.writable ? "externaldrive.fill" : "lock.fill").font(.title2).foregroundStyle(Theme.accent).frame(width: 34)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(root.name).font(.headline)
                                if let free = root.free, let total = root.total, total > 0 {
                                    ProgressView(value: Double(total - free), total: Double(total)).tint(Theme.accent)
                                    Text("\(Formatting.bytes(free)) free of \(Formatting.bytes(total))").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
                .overlay { if roots.isEmpty { ContentUnavailableView("No Shared Folders", systemImage: "externaldrive.badge.xmark") } }
            }
            .navigationTitle("Files")
            .toolbar { UploadButton(kind: .photos) }
        }
    }
}

private struct FolderView: View {
    enum Order: String, CaseIterable, Identifiable { case name = "Name", date = "Date", size = "Size"; var id: String { rawValue } }
    enum Transfer: Identifiable { case copy([String]), move([String]); var id: String { switch self { case .copy: "copy"; case .move: "move" } }
        var paths: [String] { switch self { case .copy(let p), .move(let p): p } }
        var moves: Bool { if case .move = self { true } else { false } }
    }
    let path: String
    @Environment(Navigator.self) private var nav
    @Environment(AppModel.self) private var app
    @AppStorage("filesOrder") private var order = Order.name
    @AppStorage("filesShowHidden") private var showsHidden = false
    @State private var selection: Set<String> = []
    @State private var isSelecting = false
    @State private var isImporting = false
    @State private var isNaming = false
    @State private var renaming: FileEntry?
    @State private var deleting: [FileEntry] = []
    @State private var transfer: Transfer?
    @State private var name = ""
    @State private var isTargeted = false

    var body: some View {
        ResourceView(.files(path)) { listing, _ in
            let entries = sorted(listing.entries)
            List(selection: $selection) {
                ActivityRows()
                ForEach(entries) { row($0, entries) }
            }
            .overlay { if entries.isEmpty, app.uploads.uploads.isEmpty { ContentUnavailableView("Empty Folder", systemImage: "folder", description: Text("Drop files here or use the Upload button.")) } }
            .toolbar { toolbar(entries) }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
        #endif
        .navigationTitle(path.split(separator: "/").last.map(String.init) ?? path)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
            if files.count < urls.count { app.toast = Toast(message: "Folders can't be uploaded. Drop their files instead.", symbol: "folder.badge.questionmark", isError: true) }
            app.uploads.add(files, to: path, app)
            return !files.isEmpty
        } isTargeted: { isTargeted = $0 }
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent, lineWidth: 3).background(Theme.accent.opacity(0.08)).allowsHitTesting(false).ignoresSafeArea() } }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): app.uploads.add(urls, to: path, app)
            case .failure(let error): app.show(error)
            }
        }
        .alert("New Folder", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { if await app.attempt(nil, { try await $0.makeFolder(in: path, named: name) }) { app.contentsChanged() } } }
        }
        .alert("Rename", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { entry in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { if await app.attempt(nil, { try await $0.renameFile(entry.path, to: name) }) { app.contentsChanged() } } }
        }
        .confirmationDialog(deleting.count == 1 ? "Delete “\(deleting[0].name)”?" : "Delete \(deleting.count) items?",
                            isPresented: Binding { !deleting.isEmpty } set: { if !$0 { deleting = [] } }, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { [deleting] in
                Task { await app.attempt("Moving to the trash…") { _ = try await $0.deleteFiles(deleting.map(\.path)) } }
                selection = []
                isSelecting = false
            }
        } message: { Text("You can recover it from the trash of your server for 30 days. Servers without a trash delete it for good.") }
        .sheet(item: $transfer) { t in
            FolderPicker(title: t.moves ? "Move To" : "Copy To", action: t.moves ? "Move" : "Copy") { target in
                Task { await app.attempt(t.moves ? "Moving…" : "Copying…") { _ = try await $0.transfer(t.paths, to: target, move: t.moves) } }
                selection = []
                isSelecting = false
            }
        }
    }

    private func sorted(_ all: [FileEntry]) -> [FileEntry] {
        all.filter { showsHidden || !$0.isSystem }.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }
            switch order {
            case .date where a.modified != b.modified: return (a.modified ?? 0) > (b.modified ?? 0)
            case .size where a.size != b.size: return a.size > b.size
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    @ViewBuilder private func row(_ entry: FileEntry, _ all: [FileEntry]) -> some View {
        let label = HStack(spacing: 14) {
            Image(systemName: entry.symbol).font(.title3).foregroundStyle(entry.isDir ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary)).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).lineLimit(2)
                HStack(spacing: 6) {
                    if !entry.isDir { Text(Formatting.bytes(entry.size)); Text("·"); Text(entry.kind.capitalized) }
                    if let d = entry.modifiedDate { if !entry.isDir { Text("·") }; Text(d.formatted(date: .abbreviated, time: .shortened)) }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        Group { if entry.isDir { NavigationLink(value: Route.files(path: entry.path)) { label } } else { label } }
            .tag(entry.path)
            .contextMenu {
                // Acts on the whole selection when the row is part of it.
                let targets = selection.contains(entry.path) && selection.count > 1 ? all.filter { selection.contains($0.path) } : [entry]
                if targets.count == 1 { Button("Rename…", systemImage: "pencil") { name = entry.name; renaming = entry } }
                if targets.count == 1, ["video", "audio", "photo"].contains(entry.kind) { Button("Edit Details…", systemImage: "info.circle") { nav.sheet = .edit(.path(entry.path)) } }
                Button("Move…", systemImage: "folder") { transfer = .move(targets.map(\.path)) }
                Button("Copy…", systemImage: "doc.on.doc") { transfer = .copy(targets.map(\.path)) }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = targets }
            }
            .swipeActions { Button("Delete", systemImage: "trash") { deleting = [entry] }.tint(.red) }
    }

    @ToolbarContentBuilder private func toolbar(_ entries: [FileEntry]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isSelecting || !selection.isEmpty {
                let chosen = entries.filter { selection.contains($0.path) }
                Button("Move", systemImage: "folder") { transfer = .move(chosen.map(\.path)) }.disabled(chosen.isEmpty)
                Button("Copy", systemImage: "doc.on.doc") { transfer = .copy(chosen.map(\.path)) }.disabled(chosen.isEmpty)
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = chosen }.disabled(chosen.isEmpty)
                #if os(iOS)
                Button("Done") { isSelecting = false; selection = [] }
                #endif
            } else {
                Button("Upload", systemImage: "square.and.arrow.up") { isImporting = true }
            }
            if !isSelecting {
                Menu("More", systemImage: "ellipsis") {
                    Button("New Folder…", systemImage: "folder.badge.plus") { name = ""; isNaming = true }
                    #if os(iOS)
                    Button("Select", systemImage: "checkmark.circle") { isSelecting = true }
                    #endif
                    Picker("Sort by", selection: $order) { ForEach(Order.allCases) { Text($0.rawValue).tag($0) } }
                    Toggle("Show Hidden Files", isOn: $showsHidden)
                }
            }
        }
    }
}

/// Uploads and server operations in progress.
struct ActivityRows: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let uploads = app.uploads.uploads, operations = app.operations.values.sorted { $0.id < $1.id }
        if !uploads.isEmpty || !operations.isEmpty {
            Section("Activity") {
                ForEach(operations) { op in
                    HStack {
                        if op.status == "running" { ProgressView().controlSize(.small) } else { Image(systemName: op.status == "done" ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(op.status == "done" ? .green : .orange) }
                        VStack(alignment: .leading) {
                            Text("\(op.op.capitalized): \(op.name)").lineLimit(1)
                            Text(op.message ?? (op.doneBytes > 0 ? Formatting.bytes(op.doneBytes) : op.status.capitalized)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if op.status == "running" { Button("Cancel", systemImage: "xmark.circle.fill") { Task { await app.attempt { try await $0.cancelOperation(op.id) } } }.labelStyle(.iconOnly).buttonStyle(.touch) }
                    }
                }
                ForEach(uploads) { UploadRow(upload: $0) }
                if !uploads.isEmpty, !app.uploads.isActive { Button("Clear Finished") { app.uploads.clearFinished() } }
            }
        }
    }
}
private struct UploadRow: View {
    let upload: UploadCenter.Upload
    @Environment(AppModel.self) private var app
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(upload.name).lineLimit(1)
                switch upload.state {
                case .waiting: Text("Waiting").font(.caption).foregroundStyle(.secondary)
                case .uploading: ProgressView(value: upload.progress).tint(Theme.accent)
                case .done: Text("Uploaded").font(.caption).foregroundStyle(.secondary)
                case .failed(let message): Text(message).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            if case .failed = upload.state { Button("Retry", systemImage: "arrow.clockwise") { app.uploads.retry(upload, app) }.labelStyle(.iconOnly).buttonStyle(.touch) }
            Button(upload.state == .done ? "Remove" : "Cancel", systemImage: "xmark.circle.fill") { app.uploads.cancel(upload, app) }.labelStyle(.iconOnly).buttonStyle(.touch).foregroundStyle(.secondary)
        }
    }
}

/// Chooses a folder of the server.
struct FolderPicker: View {
    let title: String
    let action: String
    let onPick: (String) -> Void
    fileprivate struct Step: Hashable {
        var path: String
        var isRoot = false
        /// The root it is in can't be changed by the server.
        var isLocked: Bool
    }
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Step] = []
    var body: some View {
        NavigationStack(path: $path) {
            ResourceView(.fileRoots) { roots, _ in
                List {
                    ForEach(roots) { r in
                        NavigationLink(value: Step(path: r.path, isRoot: true, isLocked: !r.writable)) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.name)
                                    if !r.writable { Text("Read only").font(.footnote).foregroundStyle(.secondary) }
                                }
                            } icon: { Image(systemName: r.writable ? "externaldrive.fill" : "lock.fill") }
                        }
                    }
                    if !roots.isEmpty, roots.allSatisfy({ !$0.writable }) { ReadOnlyNote() }
                }
                .overlay { if roots.isEmpty { ContentUnavailableView("No Shared Folders", systemImage: "externaldrive.badge.xmark") } }
            }
            .navigationTitle(title).inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationDestination(for: Step.self) { step in
                PickerFolder(step: step, action: "\(action) Here") {
                    onPick(step.path)
                    dismiss()
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 480)
        #endif
    }
}

struct ReadOnlyNote: View {
    var body: some View {
        Section {
            Label("The server can only read this folder, so nothing can be saved in it. With Docker, set PHOTOS_MODE=rw (only photos) or MEDIA_MODE=rw (everything) in the server's .env file and start it again.", systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// One level of the picker.
private struct PickerFolder: View {
    let step: FolderPicker.Step
    let action: String
    let onPick: () -> Void
    @Environment(AppModel.self) private var app
    @State private var isNaming = false
    @State private var name = ""
    @State private var canWrite: Bool?

    /// Older servers only say it of the roots. Below them it isn't certain, so it can be tried.
    private var isForbidden: Bool { canWrite.map { !$0 } ?? (step.isRoot && step.isLocked) }

    var body: some View {
        ResourceView(.files(step.path)) { listing, _ in
            let folders = listing.entries.filter { $0.isDir && !$0.isSystem }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            List {
                ForEach(folders) { f in NavigationLink(value: FolderPicker.Step(path: f.path, isLocked: step.isLocked)) { Label(f.name, systemImage: "folder.fill") } }
                if folders.isEmpty { Text("No subfolders").foregroundStyle(.secondary) }
                if isForbidden || (canWrite == nil && step.isLocked) { ReadOnlyNote() }
            }
            .onChange(of: listing.writable, initial: true) { canWrite = listing.writable }
        }
        .navigationTitle(step.path.split(separator: "/").last.map(String.init) ?? step.path).inlineTitle()
        .toolbar {
            ToolbarItem { Button("New Folder", systemImage: "folder.badge.plus") { name = ""; isNaming = true }.disabled(isForbidden) }
            ToolbarItem(placement: .confirmationAction) { Button(action, action: onPick).disabled(isForbidden) }
        }
        .alert("New Folder", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { if await app.attempt(nil, { try await $0.makeFolder(in: step.path, named: name) }) { app.contentsChanged() } } }
        }
    }
}
#endif
