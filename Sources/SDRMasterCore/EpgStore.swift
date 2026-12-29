import Foundation

/// Persists 1seg EPG (L-EIT) schedules per UHF channel to disk.
public final class EpgStore {
    public static var fileURL: URL {
        AppStoragePaths.appSupportFile("epg.json")
    }

    public private(set) var byChannel: [Int: [ProgramInfo]] = [:]

    public init() {
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let decoded = try? JSONDecoder().decode([String: [ProgramInfo]].self, from: data) else {
            return
        }
        var dict: [Int: [ProgramInfo]] = [:]
        for (k, v) in decoded {
            if let ch = Int(k) {
                dict[ch] = v
            }
        }
        byChannel = dict
        pruneExpired()
    }

    public func save() {
        let dir = Self.fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var encoded: [String: [ProgramInfo]] = [:]
        for (ch, list) in byChannel {
            encoded["\(ch)"] = list
        }
        if let data = try? JSONEncoder().encode(encoded) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }

    public func programs(for channel: Int) -> [ProgramInfo] {
        (byChannel[channel] ?? []).sorted {
            ($0.startTime ?? .distantFuture) < ($1.startTime ?? .distantFuture)
        }
    }

    @discardableResult
    public func merge(channel: Int, programs: [ProgramInfo]) -> Bool {
        guard !programs.isEmpty else { return false }
        var list = byChannel[channel] ?? []
        var changed = false

        for info in programs where !info.title.isEmpty {
            if let idx = list.firstIndex(where: {
                (info.eventId != 0 && $0.eventId == info.eventId) ||
                ($0.startTime != nil && $0.startTime == info.startTime && $0.title == info.title)
            }) {
                let existing = list[idx]
                if info.detail.count > existing.detail.count || info.title != existing.title || info.durationSeconds != existing.durationSeconds {
                    list[idx] = info
                    changed = true
                }
            } else {
                list.append(info)
                changed = true
            }
        }

        if changed {
            list.sort { ($0.startTime ?? .distantFuture) < ($1.startTime ?? .distantFuture) }
            byChannel[channel] = list
            pruneExpired()
            save()
        }
        return changed
    }

    public func pruneExpired(now: Date = Date()) {
        for (ch, list) in byChannel {
            let kept = list.filter { info in
                guard let start = info.startTime else { return true }
                let end = start.addingTimeInterval(TimeInterval(max(60, info.durationSeconds)))
                return end > now.addingTimeInterval(-300) // keep up to 5 min past end
            }
            byChannel[ch] = kept
        }
    }
}
