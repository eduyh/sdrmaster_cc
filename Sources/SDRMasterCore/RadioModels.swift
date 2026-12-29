import Foundation

public enum AppMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case radio = "radio"
    case tv = "tv"
    case data = "data"
    case amateur = "amateur"
    case other = "other"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .radio: return "ラジオ"
        case .tv: return "ワンセグ"
        case .data: return "データ受信"
        case .amateur: return "アマチュア無線"
        case .other: return "その他"
        }
    }
}

public enum RadioBand: String, Codable, CaseIterable, Identifiable, Sendable {
    case fm = "fm"
    case am = "am"
    case sw = "sw"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .fm: return "FM / ワイドFM"
        case .am: return "AM 中波"
        case .sw: return "短波 SW"
        }
    }

    public var minFreqHz: UInt32 {
        switch self {
        case .fm: return 76_000_000
        case .am: return 522_000
        case .sw: return 2_300_000
        }
    }

    public var maxFreqHz: UInt32 {
        switch self {
        case .fm: return 96_000_000
        case .am: return 1_701_000
        case .sw: return 26_100_000
        }
    }

    public var defaultMode: RadioMode {
        switch self {
        case .fm: return .wfm
        case .am: return .am
        case .sw: return .am
        }
    }
}

public enum RadioMode: Int, Codable, CaseIterable, Identifiable, Sendable {
    case wfm = 0
    case am = 1
    case usb = 2
    case lsb = 3
    case nfm = 4

    public var id: Int { rawValue }
    public var displayName: String {
        switch self {
        case .wfm: return "WFM"
        case .am: return "AM"
        case .usb: return "USB"
        case .lsb: return "LSB"
        case .nfm: return "NFM"
        }
    }
}

public enum RfDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case both = "both"
    case spectrum = "spectrum"
    case waterfall = "waterfall"
    case off = "off"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .both: return "両方"
        case .spectrum: return "ヒストグラム"
        case .waterfall: return "WF"
        case .off: return "OFF"
        }
    }

    public var showsSpectrum: Bool {
        self == .both || self == .spectrum
    }

    public var showsWaterfall: Bool {
        self == .both || self == .waterfall
    }
}

public enum RadioAudioFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case m4a = "m4a"
    case wav = "wav"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .m4a: return "M4A (AAC 128kbps)"
        case .wav: return "WAV (無圧縮 48kHz)"
        }
    }
}

public struct RadioStationPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var freqHz: UInt32
    public var band: RadioBand
    public var mode: RadioMode
    public var isBuiltIn: Bool
    public var radikoStationId: String?

    public init(
        id: UUID = UUID(),
        name: String,
        freqHz: UInt32,
        band: RadioBand,
        mode: RadioMode,
        isBuiltIn: Bool = false,
        radikoStationId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.freqHz = freqHz
        self.band = band
        self.mode = mode
        self.isBuiltIn = isBuiltIn
        self.radikoStationId = radikoStationId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        freqHz = try c.decode(UInt32.self, forKey: .freqHz)
        band = try c.decode(RadioBand.self, forKey: .band)
        mode = try c.decode(RadioMode.self, forKey: .mode)
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        radikoStationId = try c.decodeIfPresent(String.self, forKey: .radikoStationId)
    }

    public var frequencyLabel: String {
        if band == .am {
            return "\(freqHz / 1000) kHz"
        } else {
            return String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
        }
    }

    public static let builtInPresets: [RadioStationPreset] = [
        // Osaka / Kansai FM & Wide-FM
        RadioStationPreset(name: "FM COCOLO", freqHz: 76_500_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "CCL"),
        RadioStationPreset(name: "FM802", freqHz: 80_200_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "802"),
        RadioStationPreset(name: "FM大阪", freqHz: 85_100_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "FMO"),
        RadioStationPreset(name: "NHK-FM 大阪", freqHz: 88_100_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "JOAK-FM"),
        RadioStationPreset(name: "MBSラジオ (ワイドFM)", freqHz: 90_600_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "MBS"),
        RadioStationPreset(name: "ラジオ大阪 (ワイドFM)", freqHz: 91_900_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "OBC"),
        RadioStationPreset(name: "ABCラジオ (ワイドFM)", freqHz: 93_300_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "ABC"),
        RadioStationPreset(name: "Kiss FM KOBE", freqHz: 89_900_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "KISSFMKOBE"),
        // Tokyo FM & Wide-FM
        RadioStationPreset(name: "TOKYO FM", freqHz: 80_000_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "FMT"),
        RadioStationPreset(name: "J-WAVE", freqHz: 81_300_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "FMJ"),
        RadioStationPreset(name: "NHK-FM 東京", freqHz: 82_500_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "JOAK-FM"),
        RadioStationPreset(name: "TBSラジオ (ワイドFM)", freqHz: 90_500_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "TBS"),
        RadioStationPreset(name: "文化放送 (ワイドFM)", freqHz: 91_600_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "QRR"),
        RadioStationPreset(name: "ニッポン放送 (ワイドFM)", freqHz: 93_000_000, band: .fm, mode: .wfm, isBuiltIn: true, radikoStationId: "LFR"),
        // AM (Medium Wave)
        RadioStationPreset(name: "NHK第1 大阪", freqHz: 666_000, band: .am, mode: .am, isBuiltIn: true, radikoStationId: "JOBK"),
        RadioStationPreset(name: "NHK第2 大阪", freqHz: 828_000, band: .am, mode: .am, isBuiltIn: true, radikoStationId: nil),
        RadioStationPreset(name: "ABCラジオ AM", freqHz: 1_008_000, band: .am, mode: .am, isBuiltIn: true, radikoStationId: "ABC"),
        RadioStationPreset(name: "MBSラジオ AM", freqHz: 1_179_000, band: .am, mode: .am, isBuiltIn: true, radikoStationId: "MBS"),
        RadioStationPreset(name: "NHK第1 東京", freqHz: 594_000, band: .am, mode: .am, isBuiltIn: true, radikoStationId: "JOAK"),
        // Shortwave (SW)
        RadioStationPreset(name: "ラジオNIKKEI第1 (3.925)", freqHz: 3_925_000, band: .sw, mode: .am, isBuiltIn: true, radikoStationId: "RN1"),
        RadioStationPreset(name: "ラジオNIKKEI第2 (3.945)", freqHz: 3_945_000, band: .sw, mode: .am, isBuiltIn: true, radikoStationId: "RN2"),
        RadioStationPreset(name: "ラジオNIKKEI第1 (6.055)", freqHz: 6_055_000, band: .sw, mode: .am, isBuiltIn: true, radikoStationId: "RN1"),
        RadioStationPreset(name: "ラジオNIKKEI第2 (6.115)", freqHz: 6_115_000, band: .sw, mode: .am, isBuiltIn: true, radikoStationId: "RN2"),
        RadioStationPreset(name: "ラジオNIKKEI第1 (9.595)", freqHz: 9_595_000, band: .sw, mode: .am, isBuiltIn: true, radikoStationId: "RN1"),
    ]
}

public struct RadikoArea: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public static let all: [RadikoArea] = [
        RadikoArea(id: "auto", name: "自動 (IP判定)"),
        RadikoArea(id: "JP1", name: "北海道"),
        RadikoArea(id: "JP2", name: "青森県"),
        RadikoArea(id: "JP3", name: "岩手県"),
        RadikoArea(id: "JP4", name: "宮城県"),
        RadikoArea(id: "JP5", name: "秋田県"),
        RadikoArea(id: "JP6", name: "山形県"),
        RadikoArea(id: "JP7", name: "福島県"),
        RadikoArea(id: "JP8", name: "茨城県"),
        RadikoArea(id: "JP9", name: "栃木県"),
        RadikoArea(id: "JP10", name: "群馬県"),
        RadikoArea(id: "JP11", name: "埼玉県"),
        RadikoArea(id: "JP12", name: "千葉県"),
        RadikoArea(id: "JP13", name: "東京都"),
        RadikoArea(id: "JP14", name: "神奈川県"),
        RadikoArea(id: "JP15", name: "新潟県"),
        RadikoArea(id: "JP16", name: "富山県"),
        RadikoArea(id: "JP17", name: "石川県"),
        RadikoArea(id: "JP18", name: "福井県"),
        RadikoArea(id: "JP19", name: "山梨県"),
        RadikoArea(id: "JP20", name: "長野県"),
        RadikoArea(id: "JP21", name: "岐阜県"),
        RadikoArea(id: "JP22", name: "静岡県"),
        RadikoArea(id: "JP23", name: "愛知県"),
        RadikoArea(id: "JP24", name: "三重県"),
        RadikoArea(id: "JP25", name: "滋賀県"),
        RadikoArea(id: "JP26", name: "京都府"),
        RadikoArea(id: "JP27", name: "大阪府"),
        RadikoArea(id: "JP28", name: "兵庫県"),
        RadikoArea(id: "JP29", name: "奈良県"),
        RadikoArea(id: "JP30", name: "和歌山県"),
        RadikoArea(id: "JP31", name: "鳥取県"),
        RadikoArea(id: "JP32", name: "島根県"),
        RadikoArea(id: "JP33", name: "岡山県"),
        RadikoArea(id: "JP34", name: "広島県"),
        RadikoArea(id: "JP35", name: "山口県"),
        RadikoArea(id: "JP36", name: "徳島県"),
        RadikoArea(id: "JP37", name: "香川県"),
        RadikoArea(id: "JP38", name: "愛媛県"),
        RadikoArea(id: "JP39", name: "高知県"),
        RadikoArea(id: "JP40", name: "福岡県"),
        RadikoArea(id: "JP41", name: "佐賀県"),
        RadikoArea(id: "JP42", name: "長崎県"),
        RadikoArea(id: "JP43", name: "熊本県"),
        RadikoArea(id: "JP44", name: "大分県"),
        RadikoArea(id: "JP45", name: "宮崎県"),
        RadikoArea(id: "JP46", name: "鹿児島県"),
        RadikoArea(id: "JP47", name: "沖縄県"),
    ]

    public static func displayName(for id: String) -> String {
        if let found = all.first(where: { $0.id == id }) {
            return found.name
        }
        return id
    }
}

public struct RadioProgramItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var stationId: String
    public var stationName: String
    public var title: String
    public var performer: String
    public var description: String
    public var startTime: Date
    public var endTime: Date
    public var urlString: String

    public init(
        id: String,
        stationId: String,
        stationName: String,
        title: String,
        performer: String,
        description: String,
        startTime: Date,
        endTime: Date,
        urlString: String = ""
    ) {
        self.id = id
        self.stationId = stationId
        self.stationName = stationName
        self.title = title
        self.performer = performer
        self.description = description
        self.startTime = startTime
        self.endTime = endTime
        self.urlString = urlString
    }

    public func isOnAir(at date: Date = Date()) -> Bool {
        startTime <= date && date < endTime
    }

    public var timeRangeString: String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "Asia/Tokyo")
        df.dateFormat = "HH:mm"
        return "\(df.string(from: startTime)) - \(df.string(from: endTime))"
    }
}

public struct RadioStationGuide: Equatable, Sendable {
    public var stationId: String
    public var stationName: String
    public var programs: [RadioProgramItem]

    public init(stationId: String, stationName: String, programs: [RadioProgramItem]) {
        self.stationId = stationId
        self.stationName = stationName
        self.programs = programs
    }

    public func currentProgram(at date: Date = Date()) -> RadioProgramItem? {
        programs.first { $0.isOnAir(at: date) }
    }

    public func nextProgram(at date: Date = Date()) -> RadioProgramItem? {
        if let current = currentProgram(at: date) {
            return programs.first { $0.startTime >= current.endTime }
        }
        return programs.first { $0.startTime > date }
    }
}

public struct RadioTelemetry: Equatable, Sendable {
    public var stereoLocked: Bool = false
    public var signalDbfs: Float = -90
    public var snrDb: Float = 0
    public var pilotLevel: Float = 0
    public var audioPeak: Float = 0

    public init(
        stereoLocked: Bool = false,
        signalDbfs: Float = -90,
        snrDb: Float = 0,
        pilotLevel: Float = 0,
        audioPeak: Float = 0
    ) {
        self.stereoLocked = stereoLocked
        self.signalDbfs = signalDbfs
        self.snrDb = snrDb
        self.pilotLevel = pilotLevel
        self.audioPeak = audioPeak
    }
}

public struct RadioScanHit: Identifiable, Equatable, Sendable {
    public var id: UInt32 { freqHz }
    public var freqHz: UInt32
    public var band: RadioBand
    public var mode: RadioMode
    public var stationName: String
    public var signalDbfs: Float
    public var snrDb: Float
    public var stereoLocked: Bool

    public init(
        freqHz: UInt32,
        band: RadioBand,
        mode: RadioMode,
        stationName: String,
        signalDbfs: Float,
        snrDb: Float,
        stereoLocked: Bool = false
    ) {
        self.freqHz = freqHz
        self.band = band
        self.mode = mode
        self.stationName = stationName
        self.signalDbfs = signalDbfs
        self.snrDb = snrDb
        self.stereoLocked = stereoLocked
    }

    public var frequencyLabel: String {
        if band == .am {
            return "\(freqHz / 1000) kHz"
        } else {
            return String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
        }
    }
}

public struct RadioScanProgress: Equatable, Sendable {
    public var isScanning: Bool = false
    public var band: RadioBand = .fm
    public var startFreqHz: UInt32 = 76_000_000
    public var endFreqHz: UInt32 = 95_000_000
    public var currentFreqHz: UInt32 = 76_000_000
    public var statusText: String = ""
    public var foundStations: [RadioScanHit] = []

    public init() {}

    public var fraction: Double {
        guard endFreqHz > startFreqHz else { return 0 }
        let val = Double(currentFreqHz - startFreqHz) / Double(endFreqHz - startFreqHz)
        return max(0, min(1, val))
    }
}

public enum RadioPresetStore {
    public static var fileURL: URL {
        AppStoragePaths.appSupportFile("radio_presets.json")
    }

    public static func load() -> [RadioStationPreset] {
        guard let data = try? Data(contentsOf: fileURL),
              let custom = try? JSONDecoder().decode([RadioStationPreset].self, from: data) else {
            return RadioStationPreset.builtInPresets
        }
        return custom
    }

    public static func save(_ presets: [RadioStationPreset]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(presets) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
