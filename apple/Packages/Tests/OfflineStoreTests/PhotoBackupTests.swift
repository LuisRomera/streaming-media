import APIClient
@testable import CoreModels
import Foundation
@testable import OfflineStore
import Testing

/// Folder of a server, in memory.
private actor FakeServer {
    var files: [String: FileEntry] = [:]
    var uploads = 0, error: APIError?
    func put(_ path: String, size: Int64, date: Date?) {
        let name = (path as NSString).lastPathComponent
        files[path] = FileEntry(name: name, path: path, isDir: false, isSymlink: false, size: size, modified: date.map { Int64($0.timeIntervalSince1970 * 1000) }, kind: "photo")
    }
    func fail(_ e: APIError?) { error = e }
    func list(_ folder: String) throws -> [FileEntry] {
        let found = files.values.filter { ($0.path as NSString).deletingLastPathComponent == folder }
        if found.isEmpty { throw APIError.server(status: 404, message: "Not found") }
        return found
    }
    func upload(_ file: URL, _ path: String, _ date: Date) throws {
        if let error { throw error }
        if files[path] != nil { throw APIError.server(status: 409, message: "Exists") }
        uploads += 1
        put(path, size: Int64(try Data(contentsOf: file).count), date: date)
    }
}

struct PhotoBackupTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let date = Date(timeIntervalSince1970: 1_767_139_200) // 31 December 2025 in UTC
    private let server = FakeServer()
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }

    private func backup(_ log: String = "log") -> PhotoBackup {
        PhotoBackup(BackupDestination(folder: "/photos", subfolder: "/iPhone//.x/../"), log: folder.appending(path: log), calendar: utc,
                    list: { [server] in try await server.list($0) }, upload: { [server] in try await server.upload($0, "\($1)/\($2)", $3) })
    }
    private func file(_ bytes: Int) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: UUID().uuidString)
        try Data(count: bytes).write(to: url)
        return url
    }
    private func item(_ id: String, _ name: String = "IMG_0001.HEIC") -> BackupItem {
        BackupItem(id: id, original: name, ext: (name as NSString).pathExtension, date: date)
    }

    @Test func namesTheServerAccepts() {
        #expect(BackupDestination(folder: "/p", subfolder: " Luis: iPhone /../.hidden/").subfolder == "Luis iPhone/hidden")
        #expect(BackupDestination(folder: "/p", subfolder: "").month(date, utc) == "2025/12")
        #expect(BackupItem(id: "a", original: "IMG_1.HEIC", ext: "JPG", date: date).name == "IMG_1.JPG")
        #expect(BackupItem(id: "a", original: ".HEIC", ext: "heic", date: date).name == "HEIC.heic")
        #expect(BackupItem(id: "a", original: "..", ext: "", date: date).name == "Photo")
    }

    @Test func sendsOnce() async throws {
        let a = try file(10), first = backup()
        #expect(try await first.send(item("1")) { a } == .sent)
        #expect(await server.files["/photos/iPhone/x/2025/12/IMG_0001.HEIC"]?.size == 10)
        #expect(try await first.send(item("1")) { a } == .alreadyThere)
        await first.save()
        // After opening the app again, and even if it was deleted on the server.
        #expect(try await backup().send(item("1")) { Issue.record("exported again"); return a } == .alreadyThere)
        #expect(await server.uploads == 1)
    }

    @Test func differentPhotosWithTheSameName() async throws {
        let a = try file(10), b = backup()
        // Same date and size: what counts is that it is another photo of this device.
        for id in ["1", "2", "3"] { #expect(try await b.send(item(id)) { a } == .sent) }
        #expect(try await b.send(item("4", "img_0001.heic")) { a } == .sent)
        #expect(await Set(server.files.keys.map { ($0 as NSString).lastPathComponent })
            == ["IMG_0001.HEIC", "IMG_0001 (2).HEIC", "IMG_0001 (3).HEIC", "img_0001 (4).heic"])
    }

    @Test func recognisesWhatIsThereAfterReinstalling() async throws {
        let a = try file(10), b = backup(), dir = "/photos/iPhone/x/2025/12/"
        await server.put(dir + "IMG_0001.HEIC", size: 99, date: date)
        #expect(try await b.send(item("1")) { Issue.record("not needed"); return a } == .alreadyThere)
        // Servers that don't keep the date: by size.
        await server.put(dir + "IMG_0002.HEIC", size: 10, date: .now)
        await server.put(dir + "IMG_0003.HEIC", size: 11, date: .now)
        let c = backup("other")
        #expect(try await c.send(item("2", "IMG_0002.HEIC")) { a } == .alreadyThere)
        #expect(try await c.send(item("3", "IMG_0003.HEIC")) { a } == .sent)
        #expect(await server.files[dir + "IMG_0003 (2).HEIC"] != nil)
        #expect(await server.files[dir + "IMG_0003.HEIC"]?.size == 11)
    }

    @Test func somethingElseTakesTheName() async throws {
        let a = try file(10), b = backup(), dir = "/photos/iPhone/x/2025/12/"
        #expect(try await b.send(item("1")) { a } == .sent)
        await server.put(dir + "IMG_0002.HEIC", size: 50, date: nil)
        // The folder was read before that file arrived.
        #expect(try await b.send(item("2", "IMG_0002.HEIC")) { a } == .sent)
        #expect(await server.files[dir + "IMG_0002.HEIC"]?.size == 50)
        #expect(await server.files[dir + "IMG_0002 (2).HEIC"]?.size == 10)
    }

    @Test func failuresAreNotRemembered() async throws {
        let a = try file(10), b = backup()
        await server.fail(.offline)
        await #expect(throws: APIError.offline) { try await b.send(item("1")) { a } }
        await #expect(throws: CocoaError.self) { try await b.send(item("2", "x.jpg")) { throw CocoaError(.fileReadUnknown) } }
        await server.fail(nil)
        #expect(await !b.log.contains("1"))
        #expect(try await b.send(item("1")) { a } == .sent)
    }
}
