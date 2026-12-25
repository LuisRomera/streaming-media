import Foundation

/// Runs one operation per key however many callers ask for it, and cancels it when all of them gave up.
actor TaskCoalescer<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        var id: UInt64
        var task: Task<Value, Error>
        var waiters: Int
    }
    private var entries: [Key: Entry] = [:]
    private var lastID: UInt64 = 0

    var count: Int { entries.count }

    func value(for key: Key, priority: TaskPriority? = nil, _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let entry: Entry
        if var existing = entries[key] {
            existing.waiters += 1
            entries[key] = existing
            entry = existing
        } else {
            lastID += 1
            entry = Entry(id: lastID, task: Task(priority: priority, operation: operation), waiters: 1)
            entries[key] = entry
        }
        let id = entry.id
        let result = await withTaskCancellationHandler {
            await entry.task.result
        } onCancel: {
            Task { await self.abandon(key, id) }
        }
        if entries[key]?.id == id { entries[key] = nil }
        try Task.checkCancellation()
        return try result.get()
    }

    private func abandon(_ key: Key, _ id: UInt64) {
        guard var entry = entries[key], entry.id == id else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            entry.task.cancel()
            entries[key] = nil
        } else {
            entries[key] = entry
        }
    }
}

/// Bounds how many images are decoded at once, so that fast scrolling doesn't use every core.
actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ width: Int) { free = max(1, width) }
    func enter() async {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }
    func leave() {
        // The most recent request is the one on screen.
        if let next = waiting.popLast() { next.resume() } else { free += 1 }
    }
}
