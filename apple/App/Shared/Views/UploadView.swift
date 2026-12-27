#if !os(tvOS)
import APIClient
import CoreModels
import DesignSystem
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Opens the upload screen.
struct UploadButton: View {
    let kind: UploadKind
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        Button("Upload…", systemImage: "square.and.arrow.up") { nav.sheet = .upload(kind) }.disabled(app.isOffline)
    }
}

/// Sends files to a library. The server says which folder and name each one gets, and the person can correct it.
struct UploadView: View {
    private struct Item: Identifiable, Hashable {
        let source: UploadSource
        var details: UploadDetails?
        var id: UUID { source.id }
    }
    private struct Question: Hashable {
        var place: UploadPlace?
        var sub: String
        var items: [Item]
    }
    @State private var kind: UploadKind
    @State private var places: [UploadPlace]?
    @State private var folder: String?
    @State private var sub = ""
    @State private var items: [Item] = []
    @State private var plans: [UUID: UploadPlan] = [:]
    /// What the plans answer.
    @State private var answered: Question?
    @State private var error: String?
    @State private var photos: [PhotosPickerItem] = []
    @State private var isChoosingPhotos = false
    @State private var isChoosingFiles = false
    @State private var fileTypes: [UTType] = [.item]
    /// Copying from Photos: how many are done.
    @State private var copied: Int?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    init(kind: UploadKind) { _kind = State(initialValue: kind) }

    private var own: [UploadPlace] { places?.filter { $0.kind == kind.rawValue } ?? [] }
    private var place: UploadPlace? { own.first { $0.folder == folder } ?? own.first(where: \.writable) ?? own.first }
    private var question: Question { Question(place: place, sub: kind.isLoose ? sub : "", items: items) }

    var body: some View {
        let ready = items.filter { plans[$0.id]?.path != nil && plans[$0.id]?.exists == false }
        let size = ready.reduce(0) { $0 + $1.source.size }
        let isFull = place?.free.map { size > $0 } ?? false
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $kind) { ForEach(UploadKind.allCases) { Text($0.title).tag($0) } }
                    if own.count > 1 {
                        Picker("Save In", selection: Binding { place?.folder } set: { folder = $0 }) { ForEach(own) { Text($0.label).tag(String?.some($0.folder)) } }
                    }
                    if kind.isLoose, place?.writable == true {
                        TextField("Folder", text: $sub, prompt: Text(kind == .photos ? "Folder (optional): 2026/Summer" : "Folder (optional): Artist/Album")).autocorrectionDisabled()
                    }
                }
                if let place {
                    if place.writable { chooser } else { ReadOnlyNote() }
                } else if places != nil {
                    Section { Text("There is no library of this type yet. Add one in Libraries, with the folder where the files should be kept.").foregroundStyle(.secondary) }
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
                if isFull, let free = place?.free { Section { Label("Not enough space: \(Formatting.bytes(size)) to send, \(Formatting.bytes(free)) free.", systemImage: "externaldrive.badge.exclamationmark").foregroundStyle(.red) } }
                if place?.writable == true { list(ready.count, size) }
                if !app.uploads.uploads.isEmpty {
                    ActivityRows()
                    #if os(iOS)
                    if app.uploads.isActive { Text("Keep the app open until it finishes.").font(.footnote).foregroundStyle(.secondary) }
                    #endif
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Upload").inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(items.isEmpty ? "Close" : "Cancel") {
                        items.forEach { $0.source.discard() }
                        dismiss()
                    }
                 }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ready.count > 1 ? "Upload \(ready.count)" : "Upload") { upload(ready) }
                        .disabled(ready.isEmpty || isFull || copied != nil || answered != question)
                }
            }
            .photosPicker(isPresented: $isChoosingPhotos, selection: $photos, matching: kind == .photos ? .any(of: [.images, .videos]) : .videos,
                          preferredItemEncoding: .current, photoLibrary: .shared())
            .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: fileTypes, allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await add(urls) }
                case .failure(let error): self.error = error.localizedDescription
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard place?.writable == true else { return false }
                Task { await add(urls.filter(\.isFileURL)) }
                return true
            }
        }
        .interactiveDismissDisabled(!items.isEmpty || copied != nil)
        #if os(macOS)
        .frame(width: 560, height: 620)
        #endif
        .task {
            do {
                guard let client = app.client, !app.isOffline else { throw APIError.offline }
                places = try await client.uploadPlaces()
            } catch let error as APIError where error.status == 404 { self.error = "Your server needs an update for this." } catch { self.error = error.localizedDescription }
        }
        .task(id: photos) { await copyPhotos() }
        .task(id: question) { await ask(question) }
    }

    private var chooser: some View {
        Section {
            if let copied {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("Preparing \(min(copied + 1, photos.count)) of \(photos.count)…").foregroundStyle(.secondary)
                }
            } else {
                if kind != .music { Button("Choose From Photos", systemImage: "photo.on.rectangle") { isChoosingPhotos = true } }
                Button("Choose Files", systemImage: "doc") { choose(types) }
                Button("Choose a Folder", systemImage: "folder") { choose([.folder]) }
            }
        }
    }
    private var types: [UTType] {
        switch kind {
        case .photos: [.image, .movie]
        case .music: [.audio]
        // Many videos and all the subtitles have no type of their own here.
        case .movies, .shows, .documentaries: [.item]
        }
    }
    private func choose(_ types: [UTType]) {
        fileTypes = types
        isChoosingFiles = true
    }

    @ViewBuilder private func list(_ ready: Int, _ size: Int64) -> some View {
        if kind.isLoose {
            if ready > 0 { Section { Label("\(ready) \(ready == 1 ? "file" : "files") ready, \(Formatting.bytes(size))", systemImage: "checkmark.circle.fill") } }
            let others = items.filter { plans[$0.id].map { $0.exists || $0.error != nil } ?? false }
            if !others.isEmpty {
                Section("Not Uploaded") {
                    ForEach(others.prefix(100)) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.source.name).lineLimit(1)
                            Text(plans[item.id]?.error ?? "Already on the server").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if others.count > 100 { Text("And \(others.count - 100) more").foregroundStyle(.secondary) }
                }
            }
        } else {
            ForEach(items.filter { plans[$0.id]?.follows == nil }) { row($0) }
        }
    }

    private func row(_ item: Item) -> some View {
        let plan = plans[item.id]
        let subtitles = items.contains { other in plans[other.id]?.follows.map { items.indices.contains($0) && items[$0].id == item.id } ?? false }
        return Section {
            HStack {
                Text(item.source.name).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Remove", systemImage: "xmark.circle.fill") {
                    item.source.discard()
                    items.removeAll { $0.id == item.id }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.tertiary)
            }
            if let plan, plan.media == "video" || plan.media == "subtitle" {
                let details = item.details ?? plan.details
                LabeledContent("Title") { TextField("Title", text: Binding { details.title } set: { value in edit(item) { $0.title = value } }).field() }
                LabeledContent("Year") { number("Year", details.year) { value in edit(item) { $0.year = value } } }
                if plan.episodic {
                    LabeledContent("Season") { number("Season", details.season) { value in edit(item) { $0.season = value } } }
                    LabeledContent("Episode") { TextField("Episode", text: Binding { details.episode ?? "" } set: { value in edit(item) { $0.episode = value } }, prompt: Text(verbatim: "—")).field(isNumber: true) }
                }
            }
        } footer: {
            if let plan {
                VStack(alignment: .leading, spacing: 4) {
                    if let error = plan.error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } else if plan.exists { Text("Already on the server: it won't be sent again.") } else if let path = plan.path {
                        Text(verbatim: "→ \(path)")
                        if subtitles { Text("With its subtitles") }
                        if let note = plan.note { Text(note).foregroundStyle(.orange) }
                    }
                }
            }
        }
    }
    private func number(_ label: String, _ value: Int?, _ set: @escaping (Int?) -> Void) -> some View {
        TextField(label, text: Binding { value.map(String.init) ?? "" } set: { set(Int($0.trimmingCharacters(in: .whitespaces))) }, prompt: Text(verbatim: "—")).field(isNumber: true)
    }

    /// Changes one value, starting from what the server read in the name.
    private func edit(_ item: Item, _ change: (inout UploadDetails) -> Void) {
        guard let old = item.details ?? plans[item.id]?.details else { return }
        var new = old
        change(&new)
        guard new != old else { return }
        // The episodes of a show are corrected together.
        let isShow = kind == .shows && (new.title != old.title || new.year != old.year)
        for i in items.indices {
            guard var own = items[i].details ?? plans[items[i].id]?.details else { continue }
            if items[i].id == item.id { own = new } else if isShow, own.title == old.title, own.year == old.year {
                own.title = new.title
                own.year = new.year
            } else { continue }
            items[i].details = own
        }
    }

    private func add(_ urls: [URL]) async {
        let found = await UploadSource.read(urls)
        if found.isEmpty, !urls.isEmpty { error = "There are no files to upload there." } else { error = nil }
        append(found)
    }
    private func append(_ sources: [UploadSource]) {
        let known = Set(items.map { "\($0.source.name)|\($0.source.size)" })
        items += sources.filter { !known.contains("\($0.name)|\($0.size)") }.map { Item(source: $0) }
    }

    /// The picker only lends the files for a moment, so they are copied.
    private func copyPhotos() async {
        guard !photos.isEmpty else { return }
        let chosen = photos
        copied = 0
        error = nil
        var found: [UploadSource] = [], failed = 0
        // Photos without a date inside get the one of the library, if the app can see it.
        let canSee = [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        for item in chosen {
            guard let copy = try? await item.loadTransferable(type: PickedCopy.self) else { failed += 1; copied = (copied ?? 0) + 1; continue }
            var source = copy.source
            if canSee, let id = item.itemIdentifier { source.date = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject?.creationDate }
            found.append(source)
            copied = (copied ?? 0) + 1
        }
        guard !Task.isCancelled else { return found.forEach { $0.discard() } }
        append(found)
        if failed > 0 { error = failed == 1 ? "One item couldn't be read from Photos." : "\(failed) items couldn't be read from Photos." }
        copied = nil
        photos = []
    }

    private func ask(_ question: Question) async {
        guard let client = app.client, let place = question.place, place.writable, !question.items.isEmpty else { return }
        // Not for every letter.
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        do {
            let files = question.items.map { UploadCandidate(name: $0.source.name, size: $0.source.size, details: question.place?.kind == UploadKind.photos.rawValue ? nil : $0.details) }
            let result = try await client.planUploads(files, to: place, sub: question.sub)
            guard !Task.isCancelled else { return }
            plans = Dictionary(uniqueKeysWithValues: zip(question.items.map(\.id), result))
            answered = question
            error = nil
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    private func upload(_ ready: [Item]) {
        guard let place else { return }
        // A film is new when it arrives; a photo is from when it was taken.
        app.uploads.add(ready.compactMap { item in
            plans[item.id]?.path.map { UploadCenter.Upload(item.source, folder: place.folder, path: $0, modified: kind == .photos ? item.source.date : nil) }
        }, app)
        let sent = Set(ready.map(\.id))
        items.filter { !sent.contains($0.id) }.forEach { $0.source.discard() }
        items = []
        plans = [:]
    }
}

private extension View {
    func field(isNumber: Bool = false) -> some View {
        labelsHidden().multilineTextAlignment(.trailing).autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(isNumber ? .numbersAndPunctuation : .default)
            #endif
    }
}

/// The original file of something chosen in Photos.
private nonisolated struct PickedCopy: Transferable {
    let source: UploadSource
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }
    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedCopy {
        let dir = UploadSource.copies.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: url)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return PickedCopy(source: UploadSource(url: url, name: url.lastPathComponent, size: Int64(size), isCopy: true))
    }
}
#endif
