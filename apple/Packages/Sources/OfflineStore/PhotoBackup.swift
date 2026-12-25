import APIClient
import CoreModels
import Foundation

/// Where the photos of a device go on the server.
public struct BackupDestination: Sendable, Hashable {
    /// Folder of a photo library.
    public var folder: String
    /// Folders inside it, one for each device.
    public var subfolder: String
    public init(folder: String, subfolder: String) {
        self.folder = folder
        self.subfolder = Self.clean(subfolder)
    }
    /// Keeps only names that the server accepts and doesn't ignore.
    static func clean(_ path: String) -> String { path.split(separator: "/").map { cleanName(String($0)) }.filter { !$0.isEmpty }.joined(separator: "/") }

    static func cleanName(_ name: String) -> String {
        let text = name.precomposedStringWithCanonicalMapping.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !"/\\:".unicodeScalars.contains($0) }
        // The server skips names that start with these.
        return String(String(String.UnicodeScalarView(text)).drop { ".@ ".contains($0) }.prefix(100)).trimmingCharacters(in: .whitespaces)
    }

    /// Months keep the folders small: `iPhone/2026/12`.
    func month(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return (subfolder.isEmpty ? "" : subfolder + "/") + String(format: "%04d/%02d", c.year ?? 1970, c.month ?? 1)
    }
}

/// A photo or video of the device.
public struct BackupItem: Sendable, Hashable {
    public var id: String
    /// Name for the copy, with the extension of what will be sent.
    public var name: String
    public var date: Date
    public init(id: String, original: String, ext: String, date: Date) {
        self.id = id
        self.date = date
        let base = BackupDestination.cleanName((original as NSString).deletingPathExtension), ext = BackupDestination.cleanName(ext)
        name = (base.isEmpty ? "Photo" : base) + (ext.isEmpty ? "" : "." + ext)
    }
}

/// What was already sent to one server, so that it isn't sent again even if it is deleted there.
public struct BackupLog: Codable, Sendable {
    /// Path on the server of each photo.
    public private(set) var sent: [String: String] = [:]
    /// Lowercase, as some disks don't tell them apart.
    private var paths: Set<String> = []
    private enum CodingKeys: CodingKey { case sent }
    public init() {}
    public init(from decoder: Decoder) throws {
        sent = try decoder.container(keyedBy: CodingKeys.self).decode([String: String].self, forKey: .sent)
        paths = Set(sent.values.map { $0.lowercased() })
    }
    public func contains(_ id: String) -> Bool { sent[id] != nil }
    func isTaken(_ path: String) -> Bool { paths.contains(path.lowercased()) }
    mutating func add(_ id: String, _ path: String) {
        sent[id] = path
        paths.insert(path.lowercased())
    }
}

/// Sends photos one by one and remembers them. It never replaces or deletes anything on the server.
public actor PhotoBackup {
    public enum Outcome: Sendable, Equatable { case sent, alreadyThere }
    public typealias List = @Sendable (_ folder: String) async throws -> [FileEntry]
    public typealias Upload = @Sendable (_ file: URL, _ folder: String, _ name: String, _ date: Date) async throws -> Void

    /// Read when it is first needed, outside the main thread.
    public private(set) lazy var log = (try? JSONDecoder().decode(BackupLog.self, from: Data(contentsOf: file))) ?? BackupLog()
    private let destination: BackupDestination
    private let file: URL
    private let calendar: Calendar
    private let list: List
    private let upload: Upload
    /// Contents of the month being sent; most photos in a row share it.
    private var listing: (folder: String, entries: [String: FileEntry])?
    private var unsaved = 0

    public init(_ destination: BackupDestination, log file: URL, calendar: Calendar = Calendar(identifier: .gregorian), list: @escaping List, upload: @escaping Upload) {
        self.destination = destination
        self.file = file
        self.calendar = calendar
        self.list = list
        self.upload = upload
    }

    /// `export` writes the photo to a file. It may have to be downloaded from iCloud, so it is only called when needed.
    public func send(_ item: BackupItem, export: @Sendable () async throws -> URL) async throws -> Outcome {
        if log.contains(item.id) { return .alreadyThere }
        let month = destination.month(item.date, calendar)
        var exported: (url: URL, size: Int64)?
        var name = item.name, number = 1
        while true {
            try Task.checkCancellation()
            let path = "\(destination.folder)/\(month)/\(name)"
            if log.isTaken(path) {
                // Another photo with the same name.
            } else if let there = try await entries(month)[name.lowercased()] {
                // Sent before, when this device had no record of it.
                if let d = there.modifiedDate, abs(d.timeIntervalSince(item.date)) < 1 { return remember(item, path, .alreadyThere) }
                if exported == nil { exported = try await measure(export()) }
                if there.size == exported?.size { return remember(item, path, .alreadyThere) }
            } else {
                if exported == nil { exported = try await measure(export()) }
                do {
                    try await upload(exported!.url, destination.folder, "\(month)/\(name)", item.date)
                    return remember(item, path, .sent)
                } catch let error as APIError where error.status == 409 {
                    // Something else put it there after the folder was read.
                    listing = nil
                    guard try await entries(month)[name.lowercased()] != nil else { throw error }
                    continue
                }
            }
            number += 1
            let base = (item.name as NSString).deletingPathExtension, ext = (item.name as NSString).pathExtension
            name = "\(base) (\(number))" + (ext.isEmpty ? "" : ".\(ext)")
        }
    }

    private func measure(_ url: URL) throws -> (URL, Int64) {
        (url, Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
    }
    private func entries(_ month: String) async throws -> [String: FileEntry] {
        if let listing, listing.folder == month { return listing.entries }
        var found: [FileEntry] = []
        do { found = try await list("\(destination.folder)/\(month)") } catch let error as APIError where error.status == 404 {}
        let entries = Dictionary(found.map { ($0.name.precomposedStringWithCanonicalMapping.lowercased(), $0) }) { a, _ in a }
        listing = (month, entries)
        return entries
    }
    private func remember(_ item: BackupItem, _ path: String, _ outcome: Outcome) -> Outcome {
        log.add(item.id, path)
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
