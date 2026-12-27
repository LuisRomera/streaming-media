import APIClient
import CoreModels
import DesignSystem
import SwiftUI

#if !os(tvOS)
/// The form of the server for the details of a photo, song, film..., with the names of its files.
struct DetailsEditor: View {
    let target: MetadataTarget
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var form: MetadataForm?
    @State private var values: [String: String] = [:]
    @State private var names: [MediaID: String] = [:]
    @State private var writes = false
    @State private var isSaving = false
    @State private var confirmsUndo = false
    @State private var error: String?

    var body: some View {
        let changes = form.map { MetadataChanges($0, values: values, names: names, write: writes) }
        NavigationStack {
            Group {
                if let form { fields(form) } else if let error {
                    ContentUnavailableView("Can't Edit", systemImage: "pencil.slash", description: Text(error))
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .navigationTitle(form.map { "Edit \($0.heading)" } ?? "Edit Details").inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving { ProgressView().controlSize(.small) } else {
                        Button("Save") { if let form, let changes { Task { await save(form, changes) } } }
                            .disabled(form.flatMap { form in changes.map { $0.isEmpty || !$0.isValid(for: form) } } ?? true)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isSaving || changes?.isEmpty == false)
        #if os(macOS)
        .frame(width: 480, height: 560)
        #endif
        .task {
            guard form == nil else { return }
            do {
                guard let client = app.client, !app.isOffline else { throw APIError.offline }
                form = try await client.metadata(target)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func fields(_ form: MetadataForm) -> some View {
        Form {
            if let error { Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
            Section { ForEach(form.fields) { field($0) } } footer: {
                if form.what != "file" { Text("What you edit isn't changed by automatic updates.") }
            }
            if !form.files.isEmpty {
                Section(form.files.count == 1 ? "File Name" : "File Names") {
                    ForEach(form.files) { file in
                        HStack {
                            TextField("Name", text: Binding { names[file.id] ?? file.name } set: { names[file.id] = $0 })
                                .labelsHidden().autocorrectionDisabled().disabled(!file.canRename).foregroundStyle(file.canRename ? .primary : .secondary)
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                            Text(file.ext).foregroundStyle(.secondary)
                        }
                    }
                    if form.files.contains(where: { !$0.canRename }) { Text("The server can't change this folder: it is read-only.").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if form.what == "file" {
                Section {
                    Toggle("Also Write Into the File", isOn: $writes).disabled(!form.canWrite)
                } footer: {
                    Text(form.canWrite ? "Other programs will see the changes too. The picture or the sound stay the same." : "This file can't be changed by the server, so the changes are only kept there.")
                }
            }
            if form.edited {
                Button("Go Back to the File's Own Details", role: .destructive) { confirmsUndo = true }
                    .confirmationDialog("Forget what was changed by hand?", isPresented: $confirmsUndo, titleVisibility: .visible) {
                        Button("Go Back", role: .destructive) { Task { await finish(movesPhoto: true) { try await $0.undoMetadata(form) } } }
                    } message: { Text("The name of the file stays the same.") }
            }
        }
        .formStyle(.grouped).disabled(isSaving)
    }

    @ViewBuilder private func field(_ f: MetadataForm.Field) -> some View {
        let text = Binding { values[f.key] ?? f.value ?? "" } set: { values[f.key] = $0 }
        switch f.kind {
        case .date, .moment: MomentField(label: f.label, hasTime: f.kind == .moment, text: text)
        default:
            #if os(macOS)
            input(f, text)
            #else
            VStack(alignment: .leading, spacing: 3) {
                Text(f.label).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                input(f, text)
            }
            #endif
        }
    }
    private func input(_ f: MetadataForm.Field, _ text: Binding<String>) -> some View {
        TextField(f.label, text: text, prompt: Text(verbatim: "—"), axis: f.kind == .multiline ? .vertical : .horizontal)
            .lineLimit(f.kind == .multiline ? 2...8 : 1...1)
            #if os(iOS)
            .keyboardType(f.kind == .number ? .decimalPad : f.kind == .place ? .numbersAndPunctuation : .default)
            #endif
    }

    private func save(_ form: MetadataForm, _ changes: MetadataChanges) async {
        await finish(movesPhoto: changes.changes.keys.contains("taken")) { try await $0.editMetadata(form, changes) }
    }
    private func finish(movesPhoto: Bool, _ action: (APIClient) async throws -> MetadataForm) async {
        guard let client = app.client else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let result = try await action(client)
            // It now sits elsewhere in the timeline, so the viewer would show another one.
            if movesPhoto { nav.viewer = nil }
            app.contentsChanged()
            app.toast = result.warning.map { Toast(message: $0, symbol: "exclamationmark.triangle.fill", isError: true) } ?? Toast(message: "Saved")
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// A date that may be missing.
private struct MomentField: View {
    let label: String
    let hasTime: Bool
    @Binding var text: String
    var body: some View {
        if let date = ServerDate.capture(text, calendar: Self.calendar) {
            HStack {
                DatePicker(label, selection: Binding { date } set: { text = write($0) }, displayedComponents: hasTime ? [.date, .hourAndMinute] : .date)
                Button("Remove \(label)", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.tertiary)
            }
        } else {
            LabeledContent(label) { Button("Add") { text = write(.now) }.buttonStyle(.borderless) }
        }
    }
    private static let calendar = Calendar(identifier: .gregorian)
    private func write(_ date: Date) -> String { ServerDate.text(date, hasTime: hasTime, calendar: Self.calendar) }
}
#endif
