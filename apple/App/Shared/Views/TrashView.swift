#if !os(tvOS)
import APIClient
import CoreModels
import DesignSystem
import SwiftUI

/// Files deleted from the server, which keeps them for some days.
struct TrashView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: Set<UUID> = []
    @State private var isSelecting = false
    /// Asks before deleting for good.
    @State private var erasing: [Trash.Item] = []
    @State private var isBusy = false

    var body: some View {
        ResourceView(.trash, isRecent: true) { trash, loader in
            List(selection: $selection) {
                if !trash.items.isEmpty {
                    Text("\(Formatting.count(Int64(trash.items.count), "item")) taking up \(Formatting.bytes(trash.size)). Each one is deleted for good after \(trash.days) days.")
                        .font(.subheadline).foregroundStyle(.secondary).plainRow()
                }
                ForEach(trash.items) { row($0, trash, loader) }
            }
            .overlay {
                if trash.items.isEmpty {
                    ContentUnavailableView("Trash Is Empty", systemImage: "trash", description: Text("What you delete from Files or Duplicates stays here for \(trash.days) days."))
                }
            }
            .toolbar { toolbar(trash, loader) }
            .confirmationDialog(erasing.count == 1 ? "Delete “\(erasing[0].name)” for good?" : "Delete \(erasing.count) items for good?",
                                isPresented: Binding { !erasing.isEmpty } set: { if !$0 { erasing = [] } }, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { [erasing] in erase(erasing, loader) }
            } message: { Text("They can't be recovered afterwards.") }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
        #endif
        .navigationTitle("Trash")
        .disabled(isBusy)
    }

    private func row(_ item: Trash.Item, _ trash: Trash, _ loader: Loader<Trash>) -> some View {
        // Acts on the whole selection when the row is part of it.
        let targets = selection.contains(item.id) && selection.count > 1 ? trash.items.filter { selection.contains($0.id) } : [item]
        return HStack(spacing: 14) {
            Image(systemName: symbol(item)).font(.title3).foregroundStyle(item.isDir ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary)).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(2)
                Text(item.dir).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Text("\(item.isDir ? Formatting.count(item.files, "file") + " · " : "")\(Formatting.bytes(item.size)) · \(Formatting.count(Int64(item.daysLeft()), "day")) left").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !isSelecting {
                Button("Restore \(item.name)", systemImage: "arrow.uturn.backward") { restore([item], loader) }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
        .tag(item.id)
        .contextMenu {
            Button("Restore", systemImage: "arrow.uturn.backward") { restore(targets, loader) }
            Button("Delete for Good…", systemImage: "trash", role: .destructive) { erasing = targets }
        }
        .swipeActions { Button("Delete", systemImage: "trash") { erasing = [item] }.tint(.red) }
        .swipeActions(edge: .leading) { Button("Restore", systemImage: "arrow.uturn.backward") { restore([item], loader) }.tint(.green) }
    }
    private func symbol(_ item: Trash.Item) -> String {
        switch item.kind { case "folder": "folder.fill"; case "photo": "photo"; case "video": "film"; case "audio": "music.note"; default: "doc" }
    }

    @ToolbarContentBuilder private func toolbar(_ trash: Trash, _ loader: Loader<Trash>) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isSelecting || !selection.isEmpty {
                let chosen = trash.items.filter { selection.contains($0.id) }
                Button("Restore", systemImage: "arrow.uturn.backward") { restore(chosen, loader) }.disabled(chosen.isEmpty)
                Button("Delete for Good", systemImage: "trash", role: .destructive) { erasing = chosen }.disabled(chosen.isEmpty)
                #if os(iOS)
                Button("Done") { finish() }
                #endif
            } else {
                Menu("More", systemImage: "ellipsis") {
                    #if os(iOS)
                    Button("Select", systemImage: "checkmark.circle") { isSelecting = true }
                    #endif
                    Button("Restore All", systemImage: "arrow.uturn.backward") { restore(trash.items, loader) }
                    Button("Empty Trash…", systemImage: "trash", role: .destructive) { erasing = trash.items }
                }
                .disabled(trash.items.isEmpty)
            }
        }
    }

    private func restore(_ items: [Trash.Item], _ loader: Loader<Trash>) {
        run(items, loader, done: { "\(Formatting.count($0, "item")) back in place" }) { try await $0.restore($1) }
    }
    private func erase(_ items: [Trash.Item], _ loader: Loader<Trash>) {
        run(items, loader, done: { "\(Formatting.count($0, "item")) deleted" }) { try await $0.erase($1) }
    }
    private func run(_ items: [Trash.Item], _ loader: Loader<Trash>, done: @escaping (Int64) -> String, _ action: @escaping (APIClient, [UUID]) async throws -> TrashResult) {
        Task {
            isBusy = true
            defer { isBusy = false }
            var failed: [TrashResult.Failure] = []
            guard await app.attempt(nil, { failed = try await action($0, items.map(\.id)).failed }) else { return }
            finish()
            if let first = failed.first {
                app.show(APIError.server(status: 409, message: first.error))
            } else { app.toast = Toast(message: done(Int64(items.count))) }
            await loader.load(.trash, app)
            app.contentsChanged()
        }
    }
    private func finish() {
        isSelecting = false
        selection = []
    }
}
#endif
