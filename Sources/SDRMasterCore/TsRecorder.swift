import Foundation

public enum RecordingFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case mp4 = "mp4"
    case ts = "ts"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .mp4: return "MP4（QuickTime 互換）"
        case .ts: return "MPEG-TS（.ts 無劣化）"
        }
    }
    public var fileExtension: String { rawValue }
}

public struct RecordingState: Equatable, Sendable {
    public var isRecording: Bool = false
    public var outputURL: URL? = nil
    public var format: RecordingFormat = .mp4
    public var startTime: Date? = nil
    public var bytesWritten: UInt64 = 0
    public var subtitleURL: URL? = nil
    public var subtitleCount: Int = 0
    public var errorMessage: String? = nil

    public init() {}
}

/// Records live 188-byte MPEG-2 TS stream to either:
/// - `.mp4` (default): pipes TS into `ffmpeg` with `-c:v copy -c:a aac -movflags +faststart`
/// - `.ts`: writes raw 188-byte TS packets directly for zero-loss preservation
public final class TsRecorder {
    public static let defaultDirectory: URL = {
        AppStoragePaths.defaultRecordingsDirectory
    }()

    public static let ffmpegPath: String = {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/opt/homebrew/bin/ffmpeg"
    }()

    public var onStateChanged: ((RecordingState) -> Void)?

    private let queue = DispatchQueue(label: "com.sdrmaster.recorder")
    private var state = RecordingState()
    private var tsFileHandle: FileHandle?
    private var ffmpegProcess: Process?
    private var ffmpegStdin: FileHandle?
    private var buffer = Data()
    private var lastNotify = Date.distantPast

    public init() {}

    public func currentState() -> RecordingState {
        queue.sync { state }
    }

    public static func makeFilename(
        channel: Int,
        stationName: String,
        programTitle: String,
        format: RecordingFormat
    ) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let ts = df.string(from: Date())
        let parts = [
            ts,
            "ch\(channel)",
            sanitize(stationName),
            sanitize(programTitle)
        ].filter { !$0.isEmpty }
        return parts.joined(separator: "_") + "." + format.fileExtension
    }

    private static func sanitize(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(40))
    }

    public func start(outputURL: URL, format: RecordingFormat) throws {
        var thrownError: Error?
        queue.sync {
            if state.isRecording {
                stopLocked()
            }

            let dir = outputURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                thrownError = error
                return
            }

            buffer.removeAll(keepingCapacity: true)

            if format == .ts {
                FileManager.default.createFile(atPath: outputURL.path, contents: nil)
                do {
                    tsFileHandle = try FileHandle(forWritingTo: outputURL)
                } catch {
                    thrownError = error
                    return
                }
            } else {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: Self.ffmpegPath)
                proc.arguments = [
                    "-hide_banner", "-loglevel", "error",
                    "-f", "mpegts", "-i", "pipe:0",
                    "-map", "0:v:0", "-map", "0:a:0",
                    "-c:v", "copy",
                    "-c:a", "aac", "-b:a", "64k",
                    "-movflags", "+faststart",
                    "-y", outputURL.path
                ]
                let stdinPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = stdinPipe
                proc.standardError = errPipe
                proc.standardOutput = FileHandle.nullDevice

                do {
                    try proc.run()
                    ffmpegProcess = proc
                    ffmpegStdin = stdinPipe.fileHandleForWriting
                } catch {
                    thrownError = error
                    return
                }
            }

            state = RecordingState()
            state.isRecording = true
            state.outputURL = outputURL
            state.format = format
            state.startTime = Date()
            lastNotify = Date()
            onStateChanged?(state)
        }
        if let err = thrownError { throw err }
    }

    public func feedTsPacket(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard bytes.count == 188 else { return }
        let pkt = Data(bytes)
        queue.async { [weak self] in
            guard let self, self.state.isRecording else { return }
            self.buffer.append(pkt)
            if self.buffer.count >= 188 * 16 {
                self.flushLocked()
            }
        }
    }

    public func stop() -> URL? {
        queue.sync {
            stopLocked()
        }
    }

    private func flushLocked() {
        guard !buffer.isEmpty else { return }
        let chunk = buffer
        buffer.removeAll(keepingCapacity: true)

        if state.format == .ts, let fh = tsFileHandle {
            do {
                try fh.write(contentsOf: chunk)
                state.bytesWritten += UInt64(chunk.count)
            } catch {
                state.errorMessage = error.localizedDescription
            }
        } else if state.format == .mp4, let fh = ffmpegStdin {
            do {
                try fh.write(contentsOf: chunk)
                state.bytesWritten += UInt64(chunk.count)
            } catch {
                // ffmpeg may exit early if stream interrupted
                state.errorMessage = "録画パイプ書き込みエラー: \(error.localizedDescription)"
            }
        }

        let now = Date()
        if now.timeIntervalSince(lastNotify) >= 0.4 {
            lastNotify = now
            onStateChanged?(state)
        }
    }

    @discardableResult
    private func stopLocked() -> URL? {
        guard state.isRecording else { return nil }
        flushLocked()
        let savedURL = state.outputURL

        if let fh = tsFileHandle {
            try? fh.close()
            tsFileHandle = nil
        }

        if let stdin = ffmpegStdin {
            try? stdin.close()
            ffmpegStdin = nil
        }

        if let proc = ffmpegProcess {
            proc.waitUntilExit()
            if proc.terminationStatus != 0 && state.errorMessage == nil {
                state.errorMessage = "ffmpeg 終了コード: \(proc.terminationStatus)"
            }
            ffmpegProcess = nil
        }

        // Update final MP4 file size on disk
        if let url = savedURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64 {
            state.bytesWritten = size
        }

        state.isRecording = false
        onStateChanged?(state)
        return savedURL
    }
}
