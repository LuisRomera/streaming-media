import APIClient
import CoreModels
import Foundation

/// Where the photos of a device go on the server, and how.
public struct BackupDestination: Sendable, Hashable {
    /// Folder of the server. It must exist.
    public var folder: String
    /// Folders inside it that are created when needed.
    public var subfolder: String
    /// Adds folders like `2026/12`.
    public var byMonth: Bool
    /// Files with the same name are replaced. If not, photos that are already there are skipped, and different ones get a number.
    public var replaces: Bool
    public init(folder: String, subfolder: String, byMonth: Bool = true, replaces: Bool = true) {
        self.folder = folder
        self.subfolder = Self.clean(subfolder)
        self.byMonth = byMonth
        self.replaces = replaces
    }
    /// Keeps only names that the server accepts and doesn't ignore.
    static func clean(_ path: String) -> String { path.split(separator: "/").map { cleanName(String($0)) }.filter { !$0.isEmpty }.joined(separator: "/") }

    static func cleanName(_ name: String) -> String {
        let text = name.precomposedStringWithCanonicalMapping.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !"/\\:".unicodeScalars.contains($0) }
        // The server skips names that start with these.
        return String(String(String.UnicodeScalarView(text)).drop { ".@ ".contains($0) }.prefix(100)).trimmingCharacters(in: .whitespaces)
    }

    /// Whole path of the folder for a photo of that date.
    func path(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return ([folder, subfolder] + (byMonth ? [String(format: "%04d/%02d", c.year ?? 1970, c.month ?? 1)] : [])).filter { !$0.isEmpty }.joined(separator: "/")
    }
}

/// A photo or video of the device.
public struct BackupItem: Sendable, Hashable {
    public var id: String
    /// Name for the copy, with the extension of what will be sent.
    public var name: String
    public var date: Date
    /// Last change on the device.
    public var changed: Date?
    /// Extension of the clip of a Live Photo.
    public var motion: String?
    public init(id: String, original: String, ext: String, date: Date, changed: Date? = nil, motion: String? = nil) {
        self.id = id
        self.motion = motion
        self.date = date
        self.changed = changed
        let base = BackupDestination.cleanName((original as NSString).deletingPathExtension), ext = BackupDestination.cleanName(ext)
        name = (base.isEmpty ? "Photo" : base) + (ext.isEmpty ? "" : "." + ext)
    }
}

/// What was already sent to one server, so that it isn't sent again even if it is deleted there.
public struct BackupLog: Codable, Sendable {
    /// Path on the server of each photo.
    public private(set) var sent: [String: String] = [:]
    /// Last change of the photo that was sent, as seconds since 1970.
    private var changes: [String: Double] = [:]
    /// Path of the clip of each Live Photo. Empty for those that were left without it.
    private(set) var motions: [String: String] = [:]
    /// Lowercase, as some disks don't tell them apart.
    private var paths: Set<String> = []
    private enum CodingKeys: CodingKey { case sent, changes, motions }
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sent = try c.decode([String: String].self, forKey: .sent)
        changes = try c.decodeIfPresent([String: Double].self, forKey: .changes) ?? [:]
        motions = try c.decodeIfPresent([String: String].self, forKey: .motions) ?? [:]
        paths = Set((Array(sent.values) + motions.values).map { $0.lowercased() })
    }
    public func contains(_ id: String) -> Bool { sent[id] != nil }
    /// Never sent, or edited since then.
    public func needs(_ id: String, changed: Date?, replaces: Bool) -> Bool {
        guard contains(id) else { return true }
        guard replaces, let changed else { return false }
        return changes[id].map { changed.timeIntervalSince1970 > $0 + 0.01 } ?? true
    }
    /// Also when it was sent by a version that only copied the still picture.
    public func needsMotion(_ id: String) -> Bool { motions[id] == nil }
    mutating func setMotion(_ id: String, _ path: String) {
        if let old = motions[id] { paths.remove(old.lowercased()) }
        motions[id] = path
        if !path.isEmpty { paths.insert(path.lowercased()) }
    }
    func isTaken(_ path: String) -> Bool { paths.contains(path.lowercased()) }
    mutating func set(_ id: String, _ path: String) {
        if let old = sent[id] { paths.remove(old.lowercased()) }
        sent[id] = path
        paths.insert(path.lowercased())
    }
    mutating func add(_ item: BackupItem, _ path: String) {
        set(item.id, path)
        changes[item.id] = item.changed?.timeIntervalSince1970
    }
}

/// What the backup needs from the server.
public struct BackupServer: Sendable {
    public var list: @Sendable (_ folder: String) async throws -> [FileEntry]
    /// `name` may have folders, which are created.
    public var upload: @Sendable (_ file: URL, _ folder: String, _ name: String, _ date: Date, _ overwrite: Bool) async throws -> Void
    public var rename: @Sendable (_ path: String, _ name: String) async throws -> Void
    public init(list: @escaping @Sendable (String) async throws -> [FileEntry],
                upload: @escaping @Sendable (URL, String, String, Date, Bool) async throws -> Void,
                rename: @escaping @Sendable (String, String) async throws -> Void) {
        self.list = list
        self.upload = upload
        self.rename = rename
    }
    public init(_ client: APIClient, progress: @escaping @Sendable (Double) -> Void) {
        self.init(list: { try await client.get("/fs/list", [URLQueryItem(name: "path", value: $0)], as: FileListing.self).entries },
                  upload: { try await client.upload($0, to: $1, name: $2, modified: $3, overwrite: $4, progress: progress) },
                  rename: { try await client.renameFile($0, to: $1) })
    }
}

/// Sends photos one by one and remembers them. It never deletes anything on the server.
public actor PhotoBackup {
    public enum Outcome: Sendable, Equatable { case sent, replaced, alreadyThere }

    /// Read when it is first needed, outside the main thread.
    public private(set) lazy var log = (try? JSONDecoder().decode(BackupLog.self, from: Data(contentsOf: file))) ?? BackupLog()
    private let destination: BackupDestination
    private let file: URL
    private let calendar: Calendar
    private let server: BackupServer
    /// Contents of the folder in use; most photos in a row share it.
    private var listing: (folder: String, entries: [String: FileEntry])?
    private var unsaved = 0

    public init(_ destination: BackupDestination, log file: URL, calendar: Calendar = Calendar(identifier: .gregorian), server: BackupServer) {
        self.destination = destination
        self.file = file
        self.calendar = calendar
        self.server = server
    }

    /// Sends a Live Photo with its clip next to it: the server joins them by their name.
    public func send(_ item: BackupItem, export: @Sendable () async throws -> URL, motion: @Sendable () async throws -> URL) async throws -> Outcome {
        let still = try await send(item, export: export)
        guard let ext = item.motion, let path = log.sent[item.id], log.needsMotion(item.id) || still == .replaced else { return still }
        let folder = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        if still == .alreadyThere, try await entries(folder)[name.lowercased()] == nil { listing = nil }
        // Without the photo, deleted there on purpose, the clip would be a loose video.
        guard try await entries(folder)[name.lowercased()] != nil || still != .alreadyThere else { return forgetMotion(item, still) }
        var wanted = ((name as NSString).deletingPathExtension as NSString).appendingPathExtension(ext) ?? name
        let old = log.motions[item.id].flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent }
        if let old, old != wanted, try await entries(folder)[old.lowercased()] != nil {
            // The photo got another name when it was edited.
            guard try await entries(folder)[wanted.lowercased()] == nil else { return still }
            try await server.rename("\(folder)/\(old)", wanted)
            listing = nil
        }
        let there = try await entries(folder)[wanted.lowercased()]
        // A video with that name that isn't of this photo stays.
        if there != nil, old == nil, log.isTaken("\(folder)/\(wanted)") { return forgetMotion(item, still) }
        if let there, !destination.replaces {
            log.setMotion(item.id, "\(folder)/\(there.name)")
            unsaved += 1
            return still
        }
        let exported = try await measure(motion())
        if let there {
            wanted = there.name
            if there.size != exported.size {
                guard old != nil, !there.isDir else { return forgetMotion(item, still) }
                try await upload(exported.url, folder, wanted, item.date, overwrite: true)
                listing = nil
            }
        } else { try await upload(exported.url, folder, wanted, item.date, overwrite: false) }
        log.setMotion(item.id, "\(folder)/\(wanted)")
        unsaved += 1
        return still == .alreadyThere ? .sent : still
    }
    private func forgetMotion(_ item: BackupItem, _ outcome: Outcome) -> Outcome {
        log.setMotion(item.id, "")
        unsaved += 1
        return outcome
    }

    /// `export` writes the photo to a file. It may have to be downloaded from iCloud, so it is only called when needed.
    public func send(_ item: BackupItem, export: @Sendable () async throws -> URL) async throws -> Outcome {
        guard log.needs(item.id, changed: item.changed, replaces: destination.replaces) else { return .alreadyThere }
        if let path = log.sent[item.id] { return try await update(item, at: path, export) }
        let folder = destination.path(item.date, calendar)
        var exported: (url: URL, size: Int64)?
        var number = 1
        while true {
            try Task.checkCancellation()
            let name = Self.numbered(item.name, number)
            if log.isTaken("\(folder)/\(name)") {
                // Another photo of this device with the same name: it is never replaced.
                number += 1
                continue
            }
            let there = try await entries(folder)[name.lowercased()]
            // The same photo, sent when this device had no record of it.
            if !destination.replaces, let d = there?.modifiedDate, abs(d.timeIntervalSince(item.date)) < 1 { return remember(item, "\(folder)/\(name)", .alreadyThere) }
            if exported == nil { exported = try await measure(export()) }
            if let there {
                if there.size == exported!.size, !there.isDir { return remember(item, "\(folder)/\(there.name)", .alreadyThere) }
                guard destination.replaces, !there.isDir else {
                    number += 1
                    continue
                }
            }
            do {
                // With the exact name that it has: on some disks another case would be another file.
                let final = there?.name ?? name
                try await upload(exported!.url, folder, final, item.date, overwrite: there != nil)
                return remember(item, "\(folder)/\(final)", there == nil ? .sent : .replaced)
            } catch let error as APIError where error.status == 409 && there == nil {
                // Something else put it there after the folder was read.
                listing = nil
                guard try await entries(folder)[name.lowercased()] != nil else { throw error }
            }
        }
    }

    /// The photo was edited after sending it. Its copy keeps its place, favorites and albums.
    private func update(_ item: BackupItem, at path: String, _ export: @Sendable () async throws -> URL) async throws -> Outcome {
        let folder = (path as NSString).deletingLastPathComponent
        var name = (path as NSString).lastPathComponent
        if try await entries(folder)[name.lowercased()] == nil { listing = nil }
        // Deleted there on purpose.
        guard let there = try await entries(folder)[name.lowercased()] else { return remember(item, path, .alreadyThere) }
        let exported = try await measure(export())
        // Marking a photo as a favorite is a change too.
        if there.size == exported.size { return remember(item, path, .alreadyThere) }
        let ext = (item.name as NSString).pathExtension
        if (name as NSString).pathExtension.lowercased() != ext.lowercased() {
            // Edited photos often change from HEIC to JPG.
            let base = ((name as NSString).deletingPathExtension as NSString).appendingPathExtension(ext) ?? name
            var number = 1, new = base
            while try await entries(folder)[new.lowercased()] != nil || log.isTaken("\(folder)/\(new)") {
                number += 1
                new = Self.numbered(base, number)
            }
            try await server.rename("\(folder)/\(there.name)", new)
            listing = nil
            name = new
            log.set(item.id, "\(folder)/\(new)")
            unsaved += 1
        }
        try await upload(exported.url, folder, name, item.date, overwrite: true)
        listing = nil
        return remember(item, "\(folder)/\(name)", .replaced)
    }

    /// Splits the path so that the folders below the chosen one are created.
    private func upload(_ file: URL, _ folder: String, _ name: String, _ date: Date, overwrite: Bool) async throws {
        let root = destination.folder
        if folder.hasPrefix(root + "/") {
            try await server.upload(file, root, folder.dropFirst(root.count + 1) + "/" + name, date, overwrite)
        } else { try await server.upload(file, folder, name, date, overwrite) }
    }
    static func numbered(_ name: String, _ number: Int) -> String {
        guard number > 1 else { return name }
        let ext = (name as NSString).pathExtension
        return "\((name as NSString).deletingPathExtension) (\(number))" + (ext.isEmpty ? "" : ".\(ext)")
    }
    private func measure(_ url: URL) throws -> (url: URL, size: Int64) {
        (url, Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
    }
    private func entries(_ folder: String) async throws -> [String: FileEntry] {
        if let listing, listing.folder == folder { return listing.entries }
        var found: [FileEntry] = []
        do { found = try await server.list(folder) } catch let error as APIError where error.status == 404 {}
        let entries = Dictionary(found.map { ($0.name.precomposedStringWithCanonicalMapping.lowercased(), $0) }) { a, _ in a }
        listing = (folder, entries)
        return entries
    }
    private func remember(_ item: BackupItem, _ path: String, _ outcome: Outcome) -> Outcome {
        log.add(item, path)
        unsaved += 1
        // The file is written whole, which with thousands of photos is slow. What is lost is found again on the server.
        if unsaved >= 25 { save() }
        return outcome
    }
    public func save() {
        guard unsaved > 0, let data = try? JSONEncoder().encode(log) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: file, options: .atomic)) != nil { unsaved = 0 }
    }
}
