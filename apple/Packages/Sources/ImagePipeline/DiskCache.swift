import CryptoKit
import Foundation

/// Original bytes of remote images, bounded in size. The least recently used go first.
actor DiskCache {
    let directory: URL
    var limit: Int
    private var total: Int?

    init(directory: URL, limit: Int) {
        self.directory = directory
        self.limit = limit
    }

    private func url(_ key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name)
    }

    func file(for key: String) -> URL? {
        var file = url(key)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var values = URLResourceValues()
        values.contentModificationDate = .now
        try? file.setResourceValues(values)
        return file
    }

    func store(_ data: Data, for key: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let before = size()
        let file = url(key)
        let replaced = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        total = before - replaced + data.count
        if before + data.count > limit { trim() }
    }

    func remove(_ key: String) {
        let file = url(key)
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if (try? FileManager.default.removeItem(at: file)) != nil { total = total.map { $0 - size } }
    }

    func setLimit(_ bytes: Int) {
        limit = bytes
        if size() > limit { trim() }
    }

    func size() -> Int {
        if let total { return total }
        let sum = entries().reduce(0) { $0 + $1.size }
        total = sum
        return sum
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
        total = 0
    }

    private func entries() -> [(url: URL, size: Int, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return files.map { file in
            let v = try? file.resourceValues(forKeys: keys)
            return (file, v?.fileSize ?? 0, v?.contentModificationDate ?? .distantPast)
        }
    }

    /// Leaves some room, so that it doesn't run again after the next image.
    private func trim() {
        let list = entries().sorted { $0.used < $1.used }
        var sum = list.reduce(0) { $0 + $1.size }
        for entry in list where sum > limit * 8 / 10 {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { sum -= entry.size }
        }
        total = sum
    }
}
