import APIClient
import CoreModels
import DesignSystem
import SwiftUI
#if !os(tvOS)
import PhotosUI
import UniformTypeIdentifiers
#endif

/// Radio stations of the internet, which play live from their own address.
struct RadioView: View {
    @Environment(AppModel.self) private var app
    @State private var stations: [Radio]?
    @State private var canEdit = false
    @State private var editing: Edited?
    @State private var removing: Radio?

    fileprivate enum Edited: Identifiable {
        case new, existing(Radio)
        var id: MediaID { if case .existing(let r) = self { r.id } else { 0 } }
        var radio: Radio? { if case .existing(let r) = self { r } else { nil } }
    }

    var body: some View {
        ScrollView {
            if let stations {
                CardGrid {
                    ForEach(stations) { station in
                        StationCard(station: station, list: stations)
                        #if !os(tvOS)
                            .contextMenu {
                                if canEdit {
                                    Button("Edit", systemImage: "pencil") { editing = .existing(station) }
                                    Button("Remove", systemImage: "trash", role: .destructive) { removing = station }
                                }
                            }
                        #endif
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .overlay {
            if stations == nil { ProgressView() } else if stations?.isEmpty == true {
                ContentUnavailableView("No Stations", systemImage: Place.radio.symbol, description: Text("Add one with the address of its stream."))
            }
        }
        .navigationTitle("Radio")
        .task(id: ReloadKey(key: "", revision: app.revision, offline: app.isOffline)) { await load() }
        #if !os(tvOS)
        .refreshable { await load() }
        .toolbar { if canEdit { Button("Add Station", systemImage: "plus") { editing = .new } } }
        .sheet(item: $editing) { StationForm(station: $0.radio) }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { station in
            Button("Remove", role: .destructive) { Task { if await app.attempt(nil, { try await $0.deleteRadio(station.id) }) { app.contentsChanged() } } }
        } message: { _ in Text("You can add it again with its address.") }
        #endif
    }
    private func load() async {
        let found = await app.stations()
        if found.list != stations { stations = found.list }
        canEdit = found.canEdit
    }
}

/// Plays the station, with the rest of the list behind the buttons of the player.
struct StationCard: View {
    let station: Radio
    let list: [Radio]
    @Environment(AppModel.self) private var app
    var body: some View {
        let isCurrent = app.audio.current?.stream == station.url
        Button {
            if isCurrent { app.audio.toggle() } else { app.audio.play(list.map(\.track), startAt: list.firstIndex(of: station) ?? 0) }
        } label: {
            MediaCard(art: Art.artwork(station.track.cover), title: station.name, subtitle: station.genre ?? "Radio", size: CGSize(width: Theme.tile, height: Theme.tile), symbol: Place.radio.symbol) {
                if isCurrent {
                    PlayingIndicator(isPlaying: app.audio.isPlaying).foregroundStyle(.white).frame(width: 38, height: 38).background(.black.opacity(0.45), in: .circle)
                        .padding(9).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
        }
        .cardButton()
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// In the place of the position of a song.
struct OnAirBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(red: 1, green: 0.36, blue: 0.36)).frame(width: 7, height: 7)
            Text("LIVE").font(.caption2.weight(.bold)).tracking(1)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Live")
    }
}

#if !os(tvOS)
private struct StationForm: View {
    let station: Radio?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var url: String
    @State private var genre: String
    @State private var picture = Picture.same
    @State private var photo: PhotosPickerItem?
    @State private var isChoosingPhoto = false
    @State private var isChoosingFile = false
    /// Once added, in case only the picture fails: saving again doesn't add it twice.
    @State private var created: MediaID?
    @State private var isSaving = false
    @State private var error: String?

    private enum Picture {
        /// The one that the station has.
        case same, none, new(Data, CGImage)
    }

    init(station: Radio?) {
        self.station = station
        _name = State(initialValue: station?.name ?? "")
        _url = State(initialValue: station?.url ?? "")
        _genre = State(initialValue: station?.genre ?? "")
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        preview.frame(width: 84, height: 84).artworkShape()
                        VStack(alignment: .leading, spacing: 10) {
                            Menu(hasPicture ? "Change Image" : "Choose Image", systemImage: "photo") {
                                Button("Photos", systemImage: "photo.on.rectangle") { isChoosingPhoto = true }
                                Button("Files", systemImage: "folder") { isChoosingFile = true }
                            }
                            .fixedSize()
                            if hasPicture { Button("Remove Image", role: .destructive) { photo = nil; picture = .none } }
                        }
                        .buttonStyle(.borderless)
                    }
                } footer: { Text("A logo or a photo. Without one, the name is shown.") }
                Section {
                    TextField("Name", text: $name)
                    TextField("Address of the Stream", text: $url, prompt: Text(verbatim: "https://"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                    TextField("Genre (optional)", text: $genre)
                } footer: { Text("Use the direct address of the audio, usually ending in .mp3 or .aac, not the page of the station.") }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .photosPicker(isPresented: $isChoosingPhoto, selection: $photo, matching: .images)
            .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.image]) { result in
                guard case .success(let file) = result else { return }
                Task {
                    await use {
                        let isOpen = file.startAccessingSecurityScopedResource()
                        defer { if isOpen { file.stopAccessingSecurityScopedResource() } }
                        return try Data(contentsOf: file)
                    }
                }
            }
            .task(id: photo) {
                guard let photo else { return }
                await use { try await photo.loadTransferable(type: Data.self) }
            }
            .navigationTitle(station == nil ? "Add Station" : "Edit Station").inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(isSaving || name.trimmingCharacters(in: .whitespaces).isEmpty || Radio.address(url).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 420)
        #else
        .presentationDetents([.large])
        #endif
    }
    private var hasPicture: Bool {
        switch picture {
        case .same: station?.image != nil
        case .none: false
        case .new: true
        }
    }
    @ViewBuilder private var preview: some View {
        if case .new(_, let image) = picture {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            let shown = Radio(id: 0, name: name.isEmpty ? "Radio" : name, url: "", image: hasPicture ? station?.image : nil)
            Artwork(Art.artwork(shown.track.cover), side: 84, symbol: Place.radio.symbol)
        }
    }
    private func use(_ load: @escaping @Sendable () async throws -> Data?) async {
        let result = await Task.detached { try await load().flatMap { JPEG.prepare($0, side: 1200) } }.result
        guard !Task.isCancelled else { return }
        if case .success(let new?) = result { (picture, error) = (.new(new.data, new.image), nil) } else { error = "The image can't be opened." }
    }
    private func save() async {
        guard let client = app.client else { return }
        isSaving = true
        defer { isSaving = false }
        let genre = genre.trimmingCharacters(in: .whitespaces)
        do {
            let id = try await client.saveRadio(station?.id ?? created, name: name, url: Radio.address(url), genre: genre.isEmpty ? nil : genre)
            created = id
            switch picture {
            case .same: break
            case .none: try await client.setRadioImage(id, nil)
            case .new(let data, _): try await client.setRadioImage(id, data)
            }
            app.contentsChanged()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
#endif
