import Foundation

/// Records decoded 48 kHz stereo Float32 radio audio to M4A (via ffmpeg) or lossless WAV.
public final class RadioRecorder {
    private let queue = DispatchQueue(label: "com.sdrmaster.radio_recorder")
    public private(set) var isRecording = false
    public private(set) var outputURL: URL?
    public private(set) var bytesWritten: UInt64 = 0
    public private(set) var startTime: Date?
    private var format: RadioAudioFormat = .m4a

    private var wavHandle: FileHandle?
    private var wavDataBytes: UInt32 = 0
    private var ffmpegProcess: Process?
    private var ffmpegStdin: FileHandle?

    public var onStateChanged: ((Bool, URL?, UInt64, Date?) -> Void)?

    public init() {}

    public static func makeFilename(
        stationName: String,
        freqHz: UInt32,
        format: RadioAudioFormat,
        programTitle: String = ""
    ) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let ts = df.string(from: Date())
        let fLabel = freqHz < 2_000_000 ? "\(freqHz / 1000)kHz" : String(format: "%.3fMHz", Double(freqHz) / 1_000_000.0)
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleanStation = stationName.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        var cleanTitle = programTitle.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        if cleanTitle.count > 40 {
            cleanTitle = String(cleanTitle.prefix(40))
        }
        let parts = [ts, "radio", fLabel, cleanStation, cleanTitle].filter { !$0.isEmpty }
        return parts.joined(separator: "_") + "." + format.rawValue
    }

    public func start(outputURL: URL, format: RadioAudioFormat) throws {
        var errOut: Error?
        queue.sync {
            if isRecording { stopLocked() }
            let dir = outputURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                errOut = error
                return
            }

            self.format = format
            self.outputURL = outputURL
            self.bytesWritten = 0
            self.wavDataBytes = 0

            if format == .wav {
                FileManager.default.createFile(atPath: outputURL.path, contents: nil)
                do {
                    let fh = try FileHandle(forWritingTo: outputURL)
                    // Write 44-byte placeholder WAV header (48kHz, stereo, 16-bit PCM)
                    let header = Self.makeWavHeader(dataBytes: 0, sampleRate: 48000, channels: 2, bitsPerSample: 16)
                    try fh.write(contentsOf: header)
                    wavHandle = fh
                } catch {
                    errOut = error
                    return
                }
            } else {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: TsRecorder.ffmpegPath)
                proc.arguments = [
                    "-hide_banner", "-loglevel", "error",
                    "-f", "f32le", "-ar", "48000", "-ac", "2", "-i", "pipe:0",
                    "-c:a", "aac", "-b:a", "128k",
                    "-movflags", "+faststart",
                    "-y", outputURL.path
                ]
                let pipe = Pipe()
                proc.standardInput = pipe
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    ffmpegProcess = proc
                    ffmpegStdin = pipe.fileHandleForWriting
                } catch {
                    errOut = error
                    return
                }
            }

            isRecording = true
            startTime = Date()
            onStateChanged?(true, outputURL, 0, startTime)
        }
        if let e = errOut { throw e }
    }

    public func feedStereoFloat32(_ ptr: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        let sampleCount = frameCount * 2
        let copy = Array(UnsafeBufferPointer(start: ptr, count: sampleCount))
        queue.async { [weak self] in
            guard let self, self.isRecording else { return }
            if self.format == .wav, let fh = self.wavHandle {
                var pcm = Data(capacity: sampleCount * 2)
                for s in copy {
                    let clamped = max(-1.0, min(1.0, s))
                    var v = Int16(clamped * 32767.0).littleEndian
                    withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
                }
                if (try? fh.write(contentsOf: pcm)) != nil {
                    self.wavDataBytes &+= UInt32(pcm.count)
                    self.bytesWritten += UInt64(pcm.count)
                }
            } else if self.format == .m4a, let fh = self.ffmpegStdin {
                let data = copy.withUnsafeBytes { Data($0) }
                if (try? fh.write(contentsOf: data)) != nil {
                    self.bytesWritten += UInt64(data.count)
                }
            }
        }
    }

    @discardableResult
    public func stop() -> URL? {
        queue.sync { stopLocked() }
    }

    @discardableResult
    private func stopLocked() -> URL? {
        guard isRecording else { return nil }
        let url = outputURL

        if let fh = wavHandle {
            let hdr = Self.makeWavHeader(dataBytes: wavDataBytes, sampleRate: 48000, channels: 2, bitsPerSample: 16)
            try? fh.seek(toOffset: 0)
            try? fh.write(contentsOf: hdr)
            try? fh.close()
            wavHandle = nil
        }

        if let stdin = ffmpegStdin {
            try? stdin.close()
            ffmpegStdin = nil
        }

        if let proc = ffmpegProcess {
            proc.waitUntilExit()
            ffmpegProcess = nil
        }

        if let url,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let sz = attrs[.size] as? UInt64 {
            bytesWritten = sz
        }

        isRecording = false
        onStateChanged?(false, url, bytesWritten, startTime)
        return url
    }

    private static func makeWavHeader(dataBytes: UInt32, sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16) -> Data {
        var d = Data()
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        d.append(contentsOf: "RIFF".utf8)
        appendLE(36 &+ dataBytes)
        d.append(contentsOf: "WAVE".utf8)
        d.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        d.append(contentsOf: "data".utf8)
        appendLE(dataBytes)
        return d
    }
}
