import Foundation

/// Incremental parser of `text/event-stream`.
public struct EventStreamParser: Sendable {
    private var line: [UInt8] = []
    private var data: [String] = []
    private var lastWasCR = false
    public init() {}

    /// Returns the payload of an event when `byte` completes it.
    public mutating func feed(_ byte: UInt8) -> String? {
        if byte == 0x0A, lastWasCR {
            lastWasCR = false
            return nil
        }
        lastWasCR = byte == 0x0D
        guard byte == 0x0A || byte == 0x0D else {
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        guard line.isEmpty else {
            let text = String(decoding: line, as: UTF8.self)
            if text.hasPrefix("data:") {
                let value = text.dropFirst(5)
                data.append(String(value.first == " " ? value.dropFirst() : value))
            }
            // Comments (":" keep-alives) and other fields carry nothing we use.
            return nil
        }
        guard !data.isEmpty else { return nil }
        defer { data.removeAll() }
        return data.joined(separator: "\n")
    }
}
