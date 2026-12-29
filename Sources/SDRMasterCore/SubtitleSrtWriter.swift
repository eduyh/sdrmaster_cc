import Foundation

/// Thread-safe UTF-8 SubRip (.srt) subtitle writer for recorded ARIB STD-B24 1seg captions.
public final class SubtitleSrtWriter {
    private struct Cue {
        var start: Double
        var end: Double
        var text: String
    }

    private struct OpenCue {
        var start: Double
        var text: String
    }

    private let lock = NSLock()
    private var srtURL: URL?
    private var startDate: Date = Date()
    private var openCue: OpenCue?
    private var cues: [Cue] = []
    private var active: Bool = false

    public init() {}

    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    public var cueCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cues.count + (openCue != nil ? 1 : 0)
    }

    public func start(mediaURL: URL, startDate: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        self.srtURL = mediaURL.deletingPathExtension().appendingPathExtension("srt")
        self.startDate = startDate
        self.openCue = nil
        self.cues.removeAll()
        self.active = true
    }

    public func recordCaption(_ message: CaptionMessage?, at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return }

        let elapsed = max(0.0, date.timeIntervalSince(startDate))
        let newText = message?.lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n") ?? ""

        if let open = openCue {
            if newText == open.text {
                // Keep existing cue open while identical text is still displayed
                return
            }
            let end = max(open.start + 0.4, min(elapsed, open.start + 8.0))
            cues.append(Cue(start: open.start, end: end, text: open.text))
            openCue = nil
        }

        if !newText.isEmpty {
            openCue = OpenCue(start: elapsed, text: newText)
        }
    }

    @discardableResult
    public func finish(at date: Date = Date()) -> URL? {
        lock.lock()
        let wasActive = active
        let url = srtURL
        if wasActive, let open = openCue {
            let elapsed = max(0.0, date.timeIntervalSince(startDate))
            let end = max(open.start + 0.5, min(elapsed, open.start + 5.0))
            cues.append(Cue(start: open.start, end: end, text: open.text))
            openCue = nil
        }
        active = false
        let finalized = cues
        srtURL = nil
        cues.removeAll()
        lock.unlock()

        guard wasActive, let url, !finalized.isEmpty else { return nil }

        var output = ""
        output.reserveCapacity(finalized.count * 64)
        for (idx, cue) in finalized.enumerated() {
            output += "\(idx + 1)\n"
            output += "\(Self.formatSrtTimestamp(cue.start)) --> \(Self.formatSrtTimestamp(cue.end))\n"
            output += "\(cue.text)\n\n"
        }

        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try output.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    public static func formatSrtTimestamp(_ seconds: Double) -> String {
        let clamped = max(0.0, seconds)
        let totalMs = Int64((clamped * 1000.0).rounded())
        let ms = totalMs % 1000
        let totalSec = totalMs / 1000
        let sec = totalSec % 60
        let totalMin = totalSec / 60
        let min = totalMin % 60
        let hours = totalMin / 60
        return String(format: "%02lld:%02lld:%02lld,%03lld", hours, min, sec, ms)
    }
}
