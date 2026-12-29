import Foundation

public enum ReservationStatus: String, Codable, Sendable {
    case scheduled
    case preTuning
    case recording
    case completed
    case failed
    case cancelled

    public var displayLabel: String {
        switch self {
        case .scheduled: return "予約中"
        case .preTuning: return "待機選局中"
        case .recording: return "録画中"
        case .completed: return "完了"
        case .failed: return "失敗"
        case .cancelled: return "中止"
        }
    }
}

public struct RecordingReservation: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var uhfChannel: Int
    public var stationName: String
    public var programTitle: String
    public var eventId: UInt16
    public var startTime: Date
    public var endTime: Date
    public var format: RecordingFormat
    public var status: ReservationStatus
    public var savedFilePath: String?
    public var subtitleFilePath: String?
    public var isHeadless: Bool
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        uhfChannel: Int,
        stationName: String,
        programTitle: String,
        eventId: UInt16 = 0,
        startTime: Date,
        endTime: Date,
        format: RecordingFormat = .mp4,
        status: ReservationStatus = .scheduled,
        savedFilePath: String? = nil,
        subtitleFilePath: String? = nil,
        isHeadless: Bool = true,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.uhfChannel = uhfChannel
        self.stationName = stationName
        self.programTitle = programTitle
        self.eventId = eventId
        self.startTime = startTime
        self.endTime = endTime
        self.format = format
        self.status = status
        self.savedFilePath = savedFilePath
        self.subtitleFilePath = subtitleFilePath
        self.isHeadless = isHeadless
        self.errorMessage = errorMessage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        uhfChannel = try c.decode(Int.self, forKey: .uhfChannel)
        stationName = try c.decodeIfPresent(String.self, forKey: .stationName) ?? ""
        programTitle = try c.decodeIfPresent(String.self, forKey: .programTitle) ?? ""
        eventId = try c.decodeIfPresent(UInt16.self, forKey: .eventId) ?? 0
        startTime = try c.decode(Date.self, forKey: .startTime)
        endTime = try c.decode(Date.self, forKey: .endTime)
        format = try c.decodeIfPresent(RecordingFormat.self, forKey: .format) ?? .mp4
        status = try c.decodeIfPresent(ReservationStatus.self, forKey: .status) ?? .scheduled
        savedFilePath = try c.decodeIfPresent(String.self, forKey: .savedFilePath)
        subtitleFilePath = try c.decodeIfPresent(String.self, forKey: .subtitleFilePath)
        isHeadless = try c.decodeIfPresent(Bool.self, forKey: .isHeadless) ?? true
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
    }

    public var timeRangeString: String {
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Tokyo")
        df.dateFormat = "MM/dd HH:mm"
        let endDf = DateFormatter()
        endDf.timeZone = TimeZone(identifier: "Asia/Tokyo")
        endDf.dateFormat = "HH:mm"
        return "\(df.string(from: startTime)) - \(endDf.string(from: endTime))"
    }
}

/// Manages timer recording reservations with JSON persistence.
public final class ReservationManager {
    public static var fileURL: URL {
        AppStoragePaths.appSupportFile("reservations.json")
    }

    public private(set) var items: [RecordingReservation] = []

    public init() {
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let decoded = try? JSONDecoder().decode([RecordingReservation].self, from: data) else {
            return
        }
        items = decoded.sorted { $0.startTime < $1.startTime }
    }

    public func save() {
        let dir = Self.fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items.sorted { $0.startTime < $1.startTime }) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }

    @discardableResult
    public func add(_ reservation: RecordingReservation) -> RecordingReservation {
        items.append(reservation)
        items.sort { $0.startTime < $1.startTime }
        save()
        return reservation
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    public func isReserved(channel: Int, eventId: UInt16, startTime: Date?) -> Bool {
        items.contains { r in
            guard r.status == .scheduled || r.status == .preTuning || r.status == .recording else { return false }
            if r.uhfChannel != channel { return false }
            if eventId != 0 && r.eventId == eventId { return true }
            if let st = startTime, abs(r.startTime.timeIntervalSince(st)) < 60 { return true }
            return false
        }
    }

    public func matchingReservation(channel: Int, eventId: UInt16, startTime: Date?) -> RecordingReservation? {
        items.first { r in
            guard r.status == .scheduled || r.status == .preTuning || r.status == .recording else { return false }
            if r.uhfChannel != channel { return false }
            if eventId != 0 && r.eventId == eventId { return true }
            if let st = startTime, abs(r.startTime.timeIntervalSince(st)) < 60 { return true }
            return false
        }
    }

    public func updateStatus(
        id: UUID,
        status: ReservationStatus,
        savedFilePath: String? = nil,
        subtitleFilePath: String? = nil,
        errorMessage: String? = nil
    ) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = status
        if let path = savedFilePath { items[idx].savedFilePath = path }
        if let srt = subtitleFilePath { items[idx].subtitleFilePath = srt }
        if let err = errorMessage { items[idx].errorMessage = err }
        save()
    }

    public func pruneOld(now: Date = Date()) {
        items.removeAll { r in
            (r.status == .completed || r.status == .cancelled || r.status == .failed) &&
            r.endTime < now.addingTimeInterval(-7 * 86400)
        }
        save()
    }
}

public struct RadioReservation: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var freqHz: UInt32
    public var band: RadioBand
    public var mode: RadioMode
    public var stationName: String
    public var programTitle: String
    public var startTime: Date
    public var endTime: Date
    public var format: RadioAudioFormat
    public var status: ReservationStatus
    public var savedFilePath: String?
    public var isHeadless: Bool
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        freqHz: UInt32,
        band: RadioBand,
        mode: RadioMode,
        stationName: String = "",
        programTitle: String = "",
        startTime: Date,
        endTime: Date,
        format: RadioAudioFormat = .m4a,
        status: ReservationStatus = .scheduled,
        savedFilePath: String? = nil,
        isHeadless: Bool = true,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.freqHz = freqHz
        self.band = band
        self.mode = mode
        self.stationName = stationName
        self.programTitle = programTitle
        self.startTime = startTime
        self.endTime = endTime
        self.format = format
        self.status = status
        self.savedFilePath = savedFilePath
        self.isHeadless = isHeadless
        self.errorMessage = errorMessage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        freqHz = try c.decode(UInt32.self, forKey: .freqHz)
        band = try c.decodeIfPresent(RadioBand.self, forKey: .band) ?? .fm
        mode = try c.decodeIfPresent(RadioMode.self, forKey: .mode) ?? band.defaultMode
        stationName = try c.decodeIfPresent(String.self, forKey: .stationName) ?? ""
        programTitle = try c.decodeIfPresent(String.self, forKey: .programTitle) ?? ""
        startTime = try c.decode(Date.self, forKey: .startTime)
        endTime = try c.decode(Date.self, forKey: .endTime)
        format = try c.decodeIfPresent(RadioAudioFormat.self, forKey: .format) ?? .m4a
        status = try c.decodeIfPresent(ReservationStatus.self, forKey: .status) ?? .scheduled
        savedFilePath = try c.decodeIfPresent(String.self, forKey: .savedFilePath)
        isHeadless = try c.decodeIfPresent(Bool.self, forKey: .isHeadless) ?? true
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
    }

    public var frequencyLabel: String {
        band == .am ? "\(freqHz / 1000) kHz" : String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
    }

    public var timeRangeString: String {
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Tokyo")
        df.dateFormat = "MM/dd HH:mm"
        let endDf = DateFormatter()
        endDf.timeZone = TimeZone(identifier: "Asia/Tokyo")
        endDf.dateFormat = "HH:mm"
        return "\(df.string(from: startTime)) - \(endDf.string(from: endTime))"
    }
}

/// Manages timer radio recording reservations with JSON persistence.
public final class RadioReservationManager {
    public let fileURL: URL

    public private(set) var items: [RadioReservation] = []

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? AppStoragePaths.appSupportFile("radio_reservations.json")
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([RadioReservation].self, from: data) else {
            return
        }
        items = decoded.sorted { $0.startTime < $1.startTime }
    }

    public func save() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items.sorted { $0.startTime < $1.startTime }) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    public func add(_ reservation: RadioReservation) -> RadioReservation {
        items.append(reservation)
        items.sort { $0.startTime < $1.startTime }
        save()
        return reservation
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    public func isReserved(freqHz: UInt32, startTime: Date) -> Bool {
        matchingReservation(freqHz: freqHz, startTime: startTime) != nil
    }

    public func matchingReservation(freqHz: UInt32, startTime: Date) -> RadioReservation? {
        items.first { r in
            guard r.status == .scheduled || r.status == .preTuning || r.status == .recording else { return false }
            guard r.freqHz == freqHz else { return false }
            return abs(r.startTime.timeIntervalSince(startTime)) < 120
        }
    }

    public func updateStatus(
        id: UUID,
        status: ReservationStatus,
        savedFilePath: String? = nil,
        errorMessage: String? = nil
    ) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = status
        if let path = savedFilePath { items[idx].savedFilePath = path }
        if let err = errorMessage { items[idx].errorMessage = err }
        save()
    }

    public func pruneOld(now: Date = Date()) {
        items.removeAll { r in
            (r.status == .completed || r.status == .cancelled || r.status == .failed) &&
            r.endTime < now.addingTimeInterval(-7 * 86400)
        }
        save()
    }
}
