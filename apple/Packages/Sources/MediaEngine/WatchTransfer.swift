import AVFoundation
import CoreModels
import Foundation

/// How a song travels to the Apple Watch, where storage and Bluetooth are scarce.
public enum WatchTransferPlan: Equatable, Sendable {
    /// Already small enough.
    case original(ext: String)
    case convert(kbps: Int)

    /// Above this average bitrate a song is worth converting.
    public static let maximumKbps = 192.0

    public static func make(ext: String?, bytes: Int64, durationMs: Int64) -> WatchTransferPlan {
        let ext = ext?.lowercased() ?? ""
        // Audiobooks and mixes don't need as much as music.
        let target = convert(kbps: durationMs > 25 * 60_000 ? 128 : 160)
        guard AudioFormat.isNative(ext), !AudioFormat.lossless.contains(ext), durationMs > 0, bytes > 0 else { return target }
        // Also catches lossless audio inside .m4a files.
        return Double(bytes) * 8 / Double(durationMs) > maximumKbps ? target : .original(ext: ext)
    }

    public func estimatedBytes(original: Int64, durationMs: Int64) -> Int64 {
        switch self {
        case .original: original
        case .convert(let kbps): durationMs * Int64(kbps) / 8
        }
    }
    public var fileExtension: String { switch self { case .original(let ext): ext; case .convert: "m4a" } }
}

#if !os(watchOS)
/// `AVAssetExportSession` doesn't let choose the bitrate, so songs go through a reader and a writer.
public enum AudioConverter {
    public enum Failure: LocalizedError {
        case unreadable, failed(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable: "The song can't be read."
            case .failed(let reason): "The song couldn't be converted: \(reason)"
            }
        }
    }

    private final class Pipe: @unchecked Sendable {
        let reader: AVAssetReader, writer: AVAssetWriter, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput
        init(_ r: AVAssetReader, _ w: AVAssetWriter, _ o: AVAssetReaderTrackOutput, _ i: AVAssetWriterInput) { (reader, writer, output, input) = (r, w, o, i) }
    }

    /// Writes `source`, a local file, as AAC in an .m4a container.
    public static func convertToAAC(_ source: URL, to target: URL, kbps: Int) async throws {
        try? FileManager.default.removeItem(at: target)
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.unreadable }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
        ])
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVEncoderBitRateKey: kbps * 1000, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
        ])
        let pipe = Pipe(try AVAssetReader(asset: asset), try AVAssetWriter(outputURL: target, fileType: .m4a), output, input)
        guard pipe.reader.canAdd(output), pipe.writer.canAdd(input) else { throw Failure.unreadable }
        pipe.reader.add(output)
        pipe.writer.add(input)
        guard pipe.reader.startReading(), pipe.writer.startWriting() else {
            throw Failure.failed((pipe.reader.error ?? pipe.writer.error)?.localizedDescription ?? "unknown error")
        }
        pipe.writer.startSession(atSourceTime: .zero)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                nonisolated(unsafe) var isDone = false
                pipe.input.requestMediaDataWhenReady(on: DispatchQueue(label: "audio-conversion", qos: .utility)) {
                    while pipe.input.isReadyForMoreMediaData, !isDone {
                        if let buffer = pipe.output.copyNextSampleBuffer(), pipe.input.append(buffer) { continue }
                        isDone = true
                        pipe.input.markAsFinished()
                        done.resume()
                    }
                }
            }
        } onCancel: { pipe.reader.cancelReading() }
        await pipe.writer.finishWriting()
        guard !Task.isCancelled else {
            try? FileManager.default.removeItem(at: target)
            throw CancellationError()
        }
        guard pipe.reader.status == .completed, pipe.writer.status == .completed else {
            try? FileManager.default.removeItem(at: target)
            throw Failure.failed((pipe.reader.error ?? pipe.writer.error)?.localizedDescription ?? "unknown error")
        }
    }
}
#endif
