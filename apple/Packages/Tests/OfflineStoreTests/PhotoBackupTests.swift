import APIClient
@testable import CoreModels
import Foundation
@testable import OfflineStore
import Testing

/// Folders of a server, in memory. The contents of a file are its size.
private actor FakeServer {
    var files: [String: FileEntry] = [:]
    var uploads = 0, error: APIError?
    func put(_ path: String, size: Int64, date: Date?) {
        let name = (path as NSString).lastPathComponent
        files[path] = FileEntry(name: name, path: path, isDir: false, isSymlink: false, size: size, modified: date.map { Int64($0.timeIntervalSince1970 * 1000) }, kind: "photo")
    }
    func fail(_ e: APIError?) { error = e }
    func delete(_ path: String) { files[path] = nil }
    func list(_ folder: String) throws -> [FileEntry] {
        let found = files.values.filter { ($0.path as NSString).deletingLastPathComponent == folder }
        if found.isEmpty { throw APIError.server(status: 404, message: "Not found") }
        return found
    }
    func upload(_ file: URL, _ path: String, _ date: Date, _ overwrite: Bool) throws {
        if let error { throw error }
        if files[path] != nil, !overwrite { throw APIError.server(status: 409, message: "Exists") }
        uploads += 1
        put(path, size: Int64(try Data(contentsOf: file).count), date: date)
    }
    func rename(_ path: String, _ name: String) throws {
        let new = (path as NSString).deletingLastPathComponent + "/" + name
        guard let old = files.removeValue(forKey: path), files[new] == nil else { throw APIError.server(status: 409, message: "Exists") }
        put(new, size: old.size, date: old.modifiedDate)
    }
    var sizes: [String: Int64] { Dictionary(uniqueKeysWithValues: files.map { (($0.key as NSString).lastPathComponent, $0.value.size) }) }
}

struct PhotoBackupTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let date = Date(timeIntervalSince1970: 1_767_139_200) // 31 December 2025 in UTC
    private let dir = "/photos/iPhone/2025/12/"
    private let server = FakeServer()
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }

    private func backup(_ log: String = "log", replaces: Bool = true) -> PhotoBackup {
        PhotoBackup(BackupDestination(folder: "/photos", subfolder: "iPhone", replaces: replaces), log: folder.appending(path: log), calendar: utc, server: BackupServer(
            list: { [server] in try await server.list($0) },
            upload: { [server] in try await server.upload($0, "\($1)/\($2)", $3, $4) },
            rename: { [server] in try await server.rename($0, $1) }))
    }
    private func file(_ bytes: Int) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: UUID().uuidString)
        try Data(count: bytes).write(to: url)
        return url
    }
    private func item(_ id: String, _ name: String = "IMG_0001.HEIC", changed: Double? = 0, motion: String? = nil) -> BackupItem {
        BackupItem(id: id, original: name, ext: (name as NSString).pathExtension, date: date, changed: changed.map { date + $0 }, motion: motion)
    }

    @Test func namesTheServerAccepts() {
        #expect(BackupDestination(folder: "/p", subfolder: " Luis: iPhone /../.hidden/").subfolder == "Luis iPhone/hidden")
        #expect(BackupDestination(folder: "/p", subfolder: "").path(date, utc) == "/p/2025/12")
        #expect(BackupDestination(folder: "/p/a", subfolder: "", byMonth: false).path(date, utc) == "/p/a")
        #expect(BackupItem(id: "a", original: "IMG_1.HEIC", ext: "JPG", date: date).name == "IMG_1.JPG")
        #expect(BackupItem(id: "a", original: "..", ext: "", date: date).name == "Photo")
    }

    @Test func sendsOnce() async throws {
        let a = try file(10), first = backup()
        #expect(try await first.send(item("1")) { a } == .sent)
        #expect(await server.files[dir + "IMG_0001.HEIC"]?.size == 10)
        await first.save()
        // After opening the app again, and even if it was deleted on the server.
        await server.delete(dir + "IMG_0001.HEIC")
        #expect(try await backup().send(item("1")) { Issue.record("exported again"); return a } == .alreadyThere)
        #expect(await server.uploads == 1)
    }

    @Test(arguments: [true, false]) func photosOfTheDeviceNeverReplaceEachOther(replaces: Bool) async throws {
        let a = try file(10), b = try file(11), c = backup(replaces: replaces)
        #expect(try await c.send(item("1")) { a } == .sent)
        #expect(try await c.send(item("2")) { a } == .sent)
        #expect(try await c.send(item("3", "img_0001.heic")) { b } == .sent)
        #expect(await server.sizes == ["IMG_0001.HEIC": 10, "IMG_0001 (2).HEIC": 10, "img_0001 (3).heic": 11])
    }

    @Test func replacesWhatWasThere() async throws {
        let a = try file(10), b = backup()
        await server.put(dir + "img_0001.heic", size: 99, date: date)
        await server.put(dir + "IMG_0002.HEIC", size: 10, date: .now)
        // With the name that it already has.
        #expect(try await b.send(item("1")) { a } == .replaced)
        // The same contents aren't sent again.
        #expect(try await b.send(item("2", "IMG_0002.HEIC")) { a } == .alreadyThere)
        #expect(await server.sizes == ["img_0001.heic": 10, "IMG_0002.HEIC": 10])
        #expect(await server.uploads == 1)
    }

    @Test func withoutReplacing() async throws {
        let a = try file(10), b = backup(replaces: false)
        await server.put(dir + "IMG_0001.HEIC", size: 99, date: date)
        #expect(try await b.send(item("1")) { Issue.record("not needed"); return a } == .alreadyThere)
        await server.put(dir + "IMG_0002.HEIC", size: 10, date: .now)
        await server.put(dir + "IMG_0003.HEIC", size: 11, date: .now)
        let c = backup("other", replaces: false)
        #expect(try await c.send(item("2", "IMG_0002.HEIC")) { a } == .alreadyThere)
        #expect(try await c.send(item("3", "IMG_0003.HEIC")) { a } == .sent)
        #expect(await server.sizes == ["IMG_0001.HEIC": 99, "IMG_0002.HEIC": 10, "IMG_0003.HEIC": 11, "IMG_0003 (2).HEIC": 10])
        // Edits aren't sent.
        #expect(try await c.send(item("3", "IMG_0003.HEIC", changed: 60)) { Issue.record("not needed"); return a } == .alreadyThere)
    }

    @Test func skipsLivePhotosThatAreThere() async throws {
        let a = try file(10), b = backup(replaces: false)
        await server.put(dir + "IMG_0001.HEIC", size: 99, date: date)
        await server.put(dir + "IMG_0001.MOV", size: 900, date: date)
        #expect(try await b.send(item("1", motion: "MOV"), export: { Issue.record("not needed"); return a }, motion: { Issue.record("not needed"); return a }) == .alreadyThere)
        #expect(await server.uploads == 0)
        #expect(await !b.log.needsMotion("1"))
        #expect(await server.sizes == ["IMG_0001.HEIC": 99, "IMG_0001.MOV": 900])
    }

    @Test func sendsEditsAgain() async throws {
        let a = try file(10), edited = try file(20), b = backup()
        await server.put(dir + "IMG_0001.JPG", size: 5, date: .now)
        #expect(try await b.send(item("1")) { a } == .sent)
        // Only marked as a favorite.
        #expect(try await b.send(item("1", changed: 60)) { a } == .alreadyThere)
        #expect(try await b.send(item("1", changed: 60)) { Issue.record("exported again"); return a } == .alreadyThere)
        #expect(try await b.send(item("1", changed: 120)) { edited } == .replaced)
        #expect(await server.sizes == ["IMG_0001.HEIC": 20, "IMG_0001.JPG": 5])
        // The format changed, and that name is of another photo.
        #expect(try await b.send(item("1", "IMG_0001.JPG", changed: 180)) { a } == .replaced)
        #expect(await server.sizes == ["IMG_0001 (2).JPG": 10, "IMG_0001.JPG": 5])
        await b.save()
        #expect(await backup().log.sent["1"] == dir + "IMG_0001 (2).JPG")
        // Deleted on the server: an edit doesn't bring it back.
        await server.delete(dir + "IMG_0001 (2).JPG")
        #expect(try await backup().send(item("1", "IMG_0001.JPG", changed: 240)) { edited } == .alreadyThere)
        #expect(await server.sizes == ["IMG_0001.JPG": 5])
    }

    @Test func somethingElseTakesTheName() async throws {
        let a = try file(10)
        for (replaces, sizes) in [(false, ["IMG_0001.HEIC": 10, "IMG_0002.HEIC": 50, "IMG_0002 (2).HEIC": 10] as [String: Int64]), (true, ["IMG_0001.HEIC": 10, "IMG_0002.HEIC": 10])] {
            for name in await server.files.keys { await server.delete(name) }
            let b = backup(replaces: replaces)
            #expect(try await b.send(item("1")) { a } == .sent)
            // The folder was read before that file arrived.
            await server.put(dir + "IMG_0002.HEIC", size: 50, date: nil)
            _ = try await b.send(item("2", "IMG_0002.HEIC")) { a }
            #expect(await server.sizes == sizes)
        }
    }

    @Test func failuresAreNotRemembered() async throws {
        let a = try file(10), b = backup()
        await server.fail(.offline)
        await #expect(throws: APIError.offline) { try await b.send(item("1")) { a } }
        await #expect(throws: CocoaError.self) { try await b.send(item("2", "x.jpg")) { throw CocoaError(.fileReadUnknown) } }
        await server.fail(nil)
        #expect(await !b.log.contains("1"))
        #expect(try await b.send(item("1")) { a } == .sent)
        // An edit that couldn't be sent stays pending.
        let edited = try file(20)
        await server.fail(.offline)
        await #expect(throws: APIError.offline) { try await b.send(item("1", changed: 60)) { edited } }
        await server.fail(nil)
        #expect(try await b.send(item("1", changed: 60)) { edited } == .replaced)
    }

    @Test func livePhotos() async throws {
        let a = try file(10), clip = try file(30), edited = try file(20), editedClip = try file(31), b = backup()
        #expect(try await b.send(item("1", motion: "MOV"), export: { a }, motion: { clip }) == .sent)
        #expect(await server.sizes == ["IMG_0001.HEIC": 10, "IMG_0001.MOV": 30])
        #expect(try await b.send(item("1", motion: "MOV"), export: { a }, motion: { Issue.record("exported again"); return clip }) == .alreadyThere)
        // Another one with the same name: both parts get the number.
        #expect(try await b.send(item("2", motion: "MOV"), export: { a }, motion: { clip }) == .sent)
        #expect(await server.sizes.keys.sorted() == ["IMG_0001 (2).HEIC", "IMG_0001 (2).MOV", "IMG_0001.HEIC", "IMG_0001.MOV"])
        // Edited: the clip follows.
        #expect(try await b.send(item("1", "IMG_0001.JPG", changed: 60, motion: "MOV"), export: { edited }, motion: { editedClip }) == .replaced)
        #expect(await server.sizes == ["IMG_0001.JPG": 20, "IMG_0001.MOV": 31, "IMG_0001 (2).HEIC": 10, "IMG_0001 (2).MOV": 30])
        // Also to another name, when that one is in use.
        for name in await server.files.keys { await server.delete(name) }
        await server.put(dir + "IMG_0005.JPG", size: 5, date: .now)
        #expect(try await b.send(item("5", "IMG_0005.HEIC", motion: "MOV"), export: { a }, motion: { clip }) == .sent)
        #expect(try await b.send(item("5", "IMG_0005.JPG", changed: 60, motion: "MOV"), export: { edited }, motion: { clip }) == .replaced)
        #expect(await server.sizes == ["IMG_0005.JPG": 5, "IMG_0005 (2).JPG": 20, "IMG_0005 (2).MOV": 30])
        await b.save()
        #expect(await backup().log.motions == b.log.motions)
    }

    @Test func clipsOfPhotosAlreadySent() async throws {
        let a = try file(10), clip = try file(30), b = backup()
        // By a version that only copied the picture.
        for (id, name) in [("1", "IMG_0001.HEIC"), ("2", "IMG_0002.HEIC"), ("3", "IMG_0003.HEIC")] { #expect(try await b.send(item(id, name)) { a } == .sent) }
        #expect(await b.log.needsMotion("1"))
        await server.delete(dir + "IMG_0002.HEIC")
        await server.put(dir + "IMG_0003.MOV", size: 900, date: date)
        await b.save()
        let c = backup()
        for (id, name) in [("1", "IMG_0001.HEIC"), ("2", "IMG_0002.HEIC"), ("3", "IMG_0003.HEIC")] {
            _ = try await c.send(item(id, name, motion: "MOV"), export: { Issue.record("exported again"); return a }, motion: { clip })
            #expect(await !c.log.needsMotion(id))
        }
        // The deleted one doesn't come back in part, and the video of someone else stays.
        #expect(await server.sizes == ["IMG_0001.HEIC": 10, "IMG_0001.MOV": 30, "IMG_0003.HEIC": 10, "IMG_0003.MOV": 900])
        // A failure leaves it pending.
        #expect(try await c.send(item("4", "IMG_0004.HEIC")) { a } == .sent)
        await #expect(throws: CocoaError.self) { try await c.send(item("4", "IMG_0004.HEIC", motion: "MOV"), export: { a }, motion: { throw CocoaError(.fileReadUnknown) }) }
        #expect(await c.log.needsMotion("4"))
    }

    @Test func readsRecordsOfTheFirstVersion() throws {
        let log = try JSONDecoder().decode(BackupLog.self, from: Data(#"{"sent":{"1":"/photos/a.jpg"}}"#.utf8))
        #expect(log.isTaken("/photos/A.jpg") && !log.needs("1", changed: date, replaces: false) && log.needs("1", changed: date, replaces: true) && log.needs("2", changed: nil, replaces: false))
    }
}
