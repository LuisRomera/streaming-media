import Foundation
import Network

/// Serves a folder to this device only. AVPlayer refuses HLS playlists that are local files, so
/// converted downloads are played through this; it works without any network.
public actor LoopbackServer {
    private let root: URL
    /// Other apps on the device can connect too, so addresses can't be guessed.
    private let secret = UUID().uuidString
    private var listener: NWListener?
    private var port: UInt16?

    public init(root: URL) { self.root = root.standardizedFileURL }

    /// Address of a file inside the folder, starting the server if needed.
    public func url(for path: String) async throws -> URL {
        if port == nil || listener?.state != .ready { try await start() }
        guard let port, let url = URL(string: "http://127.0.0.1:\(port)/\(secret)/" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path))
        else { throw URLError(.cannotConnectToHost) }
        return url
    }
    public func stop() {
        listener?.cancel()
        listener = nil
        port = nil
    }

    private func start() async throws {
        listener?.cancel()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [root, secret] connection in
            connection.start(queue: .global(qos: .userInitiated))
            Self.serve(connection, root: root, secret: secret, received: Data())
        }
        port = try await withCheckedThrowingContinuation { continuation in
            nonisolated(unsafe) var pending: CheckedContinuation<UInt16, Error>? = continuation
            // Called one at a time, on the queue below.
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: pending?.resume(returning: listener?.port?.rawValue ?? 0)
                case .failed(let error): pending?.resume(throwing: error)
                case .cancelled: pending?.resume(throwing: CancellationError())
                default: return
                }
                pending = nil
            }
            listener.start(queue: DispatchQueue(label: "loopback"))
        }
    }

    private static func serve(_ connection: NWConnection, root: URL, secret: String, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { data, _, isComplete, error in
            let received = received + (data ?? Data())
            guard let end = received.range(of: Data("\r\n\r\n".utf8)) else {
                if error != nil || isComplete || received.count > 64 << 10 { connection.cancel() } else {
                    serve(connection, root: root, secret: secret, received: received)
                }
                return
            }
            let head = String(decoding: received[..<end.lowerBound], as: UTF8.self)
            let (header, body) = response(to: head, root: root, secret: secret)
            connection.send(content: header + body, completion: .contentProcessed { error in
                if error != nil { connection.cancel() } else {
                    serve(connection, root: root, secret: secret, received: Data(received[end.upperBound...]))
                }
            })
        }
    }

    static func response(to head: String, root: URL, secret: String) -> (Data, Data) {
        func answer(_ status: String, _ extra: [String] = [], length: Int = 0) -> Data {
            Data((["HTTP/1.1 \(status)", "Content-Length: \(length)", "Accept-Ranges: bytes"] + extra).joined(separator: "\r\n").appending("\r\n\r\n").utf8)
        }
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count >= 2, request[0] == "GET" || request[0] == "HEAD" else { return (answer("405 Method Not Allowed"), Data()) }
        let path = String(request[1].prefix { $0 != "?" }).removingPercentEncoding ?? ""
        let prefix = "/\(secret)/"
        let file = root.appending(path: String(path.dropFirst(prefix.count))).standardizedFileURL
        guard path.hasPrefix(prefix), file.path.hasPrefix(root.path + "/"),
              let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return (answer("404 Not Found"), Data()) }
        let type = switch file.pathExtension {
        case "m3u8": "application/vnd.apple.mpegurl"
        case "ts": "video/mp2t"
        case "mp4", "m4s": "video/mp4"
        default: "application/octet-stream"
        }
        let isHead = request[0] == "HEAD"
        if let line = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
            let bounds = line.dropFirst(13).split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 2, let from = Int(bounds[0]), from < data.count {
                let to = min(Int(bounds[1]) ?? data.count - 1, data.count - 1)
                if to >= from {
                    let part = data.subdata(in: from..<(to + 1))
                    return (answer("206 Partial Content", ["Content-Type: \(type)", "Content-Range: bytes \(from)-\(to)/\(data.count)"], length: part.count), isHead ? Data() : part)
                }
            }
            return (answer("416 Range Not Satisfiable", ["Content-Range: bytes */\(data.count)"]), Data())
        }
        return (answer("200 OK", ["Content-Type: \(type)"], length: data.count), isHead ? Data() : data)
    }
}
