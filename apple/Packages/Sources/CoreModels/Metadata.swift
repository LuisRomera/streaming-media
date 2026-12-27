import Foundation

/// What can have its details edited.
public enum MetadataTarget: Sendable, Hashable, Identifiable {
    case file(MediaID), title(MediaID), episode(MediaID), album(MediaID)
    /// From the file manager.
    case path(String)
    public var id: Self { self }
}

/// The details of something and the names of its files, as the server says that they are edited.
public struct MetadataForm: Codable, Sendable, Hashable {
    public struct Field: Codable, Sendable, Hashable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case text, multiline, number, date, moment, place
            /// Those of newer servers are written as text.
            public init(from decoder: Decoder) throws { self = try Kind(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .text }
        }
        public var key: String
        public var label: String
        public var kind: Kind
        public var value: String?
        public var required: Bool
        public var id: String { key }
    }
    public struct File: Codable, Sendable, Hashable, Identifiable {
        public var id: MediaID
        /// Without its extension, which isn't changed.
        public var name: String
        public var ext: String
        public var canRename: Bool
    }
    public var what: String
    public var id: MediaID
    public var heading: String
    public var fields: [Field]
    public var files: [File]
    /// Whether the changes can also be kept inside the file.
    public var canWrite: Bool
    /// Whether there is something to undo.
    public var edited: Bool
    /// Why they weren't kept inside the file, after saving.
    public var warning: String?
}

/// What was changed in a form.
public struct MetadataChanges: Codable, Sendable, Hashable {
    public var changes: [String: String?] = [:]
    public var names: [String: String] = [:]
    public var write = false
    public var isEmpty: Bool { changes.isEmpty && names.isEmpty }

    public init(_ form: MetadataForm, values: [String: String], names: [MediaID: String], write: Bool) {
        for field in form.fields {
            guard let new = values[field.key]?.trimmingCharacters(in: .whitespacesAndNewlines), new != field.value ?? "" else { continue }
            changes.updateValue(new.isEmpty ? nil : new, forKey: field.key)
        }
        for file in form.files {
            guard let new = names[file.id]?.trimmingCharacters(in: .whitespacesAndNewlines), new != file.name else { continue }
            self.names[String(file.id)] = new
        }
        self.write = write && form.canWrite
    }
    /// Whether nothing that is needed was left empty.
    public func isValid(for form: MetadataForm) -> Bool {
        !names.values.contains("") && !form.fields.contains { $0.required && changes[$0.key] == .some(nil) }
    }
}
