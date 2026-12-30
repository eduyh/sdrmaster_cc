import Foundation
import CIsdbtDemod

public struct ChannelEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: Int { uhfChannel }
    public var uhfChannel: Int
    public var stationName: String
    public var lastProgramTitle: String
    public var signalSnrDb: Float
    public var frequencyMHz: Double {
        Double(rtlsdr_src_uhf_channel_freq_hz(Int32(uhfChannel))) / 1_000_000.0
    }

    public init(uhfChannel: Int, stationName: String = "", lastProgramTitle: String = "", signalSnrDb: Float = 0) {
        self.uhfChannel = uhfChannel
        self.stationName = stationName
        self.lastProgramTitle = lastProgramTitle
        self.signalSnrDb = signalSnrDb
    }

    public var displayName: String {
        stationName.isEmpty ? "UHF \(uhfChannel)ch" : stationName
    }
}

public struct SdrDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: Int { index }
    public var index: Int
    public var name: String
    public var manufacturer: String
    public var product: String
    public var serial: String
    public var isBlogV4: Bool

    public init(
        index: Int,
        name: String,
        manufacturer: String,
        product: String,
        serial: String,
        isBlogV4: Bool = false
    ) {
        self.index = index
        self.name = name
        self.manufacturer = manufacturer
        self.product = product
        self.serial = serial
        self.isBlogV4 = isBlogV4
    }

    public var selectionKey: String {
        serial.isEmpty ? "idx:\(index)" : "sn:\(serial)#\(index)"
    }

    public var displayLabel: String {
        let m = manufacturer.isEmpty ? "" : "\(manufacturer) "
        let p = product.isEmpty ? name : product
        let s = serial.isEmpty ? "" : " (SN: \(serial))"
        let tag = isBlogV4 ? " [Blog V4]" : ""
        return "\(m)\(p)\(s)\(tag)"
    }
}

public struct DemodTelemetry: Equatable, Sendable {
    public var ofdmLocked: Bool = false
    public var tmccLocked: Bool = false
    public var tsLocked: Bool = false
    public var snrDb: Float = 0
    public var merDb: Float = 0
    public var cfoHz: Float = 0
    public var scoPpm: Float = 0
    public var signalLevelDbfs: Float = -90
    public var guardIntervalDenom: Int = 0
    public var modulation: Int = 0
    public var codeRateNum: Int = 0
    public var codeRateDen: Int = 0
    public var timeInterleaving: Int = 0
    public var ewsFlag: Bool = false
    public var tsPackets: UInt64 = 0
    public var rsCorrectedBytes: UInt64 = 0
    public var rsUncorrectable: UInt64 = 0
    public var tsBitrateKbps: Float = 0

    public init() {}

    public init(from s: IsdbtStatus) {
        self.ofdmLocked = s.ofdm_locked
        self.tmccLocked = s.tmcc_locked
        self.tsLocked = s.ts_locked
        self.snrDb = s.snr_db
        self.merDb = s.mer_db
        self.cfoHz = s.cfo_hz
        self.scoPpm = s.sco_ppm
        self.signalLevelDbfs = s.signal_level_dbfs
        self.guardIntervalDenom = Int(s.guard_interval_denom)
        self.modulation = Int(s.modulation)
        self.codeRateNum = Int(s.code_rate_num)
        self.codeRateDen = Int(s.code_rate_den)
        self.timeInterleaving = Int(s.time_interleaving)
        self.ewsFlag = s.ews_flag != 0
        self.tsPackets = s.ts_packets
        self.rsCorrectedBytes = s.rs_corrected_bytes
        self.rsUncorrectable = s.rs_uncorrectable
        self.tsBitrateKbps = s.ts_bitrate_kbps
    }

    public var modulationLabel: String {
        switch modulation {
        case 1: return "QPSK"
        case 2: return "16QAM"
        case 3: return "64QAM"
        default: return "-"
        }
    }

    public var codeRateLabel: String {
        codeRateDen > 0 ? "\(codeRateNum)/\(codeRateDen)" : "-"
    }

    public var guardIntervalLabel: String {
        guardIntervalDenom > 0 ? "1/\(guardIntervalDenom)" : "-"
    }
}

public struct DeviceRfProfile: Codable, Equatable, Sendable {
    public var autoGain: Bool
    public var manualGainTenthDb: Int
    public var ppmCorrection: Int

    public init(autoGain: Bool = true, manualGainTenthDb: Int = 179, ppmCorrection: Int = 0) {
        self.autoGain = autoGain
        self.manualGainTenthDb = manualGainTenthDb
        self.ppmCorrection = ppmCorrection
    }
}

public struct ReceiverSettings: Codable, Equatable, Sendable {
    public var selectedDeviceIndex: Int = 0
    public var selectedDeviceKey: String = ""
    public var radioDeviceKey: String = ""
    public var backgroundDeviceKey: String = ""
    public var biasTeeEnabled: Bool = false
    public var autoGain: Bool = true
    public var manualGainTenthDb: Int = 179 // 17.9 dB (recommended for FC0013)
    public var ppmCorrection: Int = 0
    public var perDeviceRfProfiles: [String: DeviceRfProfile] = [:]
    public var recordingFormat: RecordingFormat = .mp4
    public var recordingDirectoryPath: String = TsRecorder.defaultDirectory.path
    public var exportSubtitleSrt: Bool = true
    public var headlessReservationDefault: Bool = true
    public var showCaptions: Bool = true
    public var captionFontSize: Double = 20.0
    public var invertIQ: Bool = false

    // Smooth video interpolation: 0=OFF (15fps), 1=30fps
    public var videoInterpMode: Int = 1

    // Radio settings
    public var radioDirectSamplingMode: Int = 2 // 2=Q-ADC, 1=I-ADC, 0=Off
    public var radioUpconverterOffsetHz: Int = 0
    public var radioStereoEnabled: Bool = true
    public var radioRecordingFormat: RadioAudioFormat = .m4a
    public var radioProgramXmlEnabled: Bool = false
    public var radioProgramAreaId: String = "auto"

    // Station QTH location (for APRS / D-PRS / ADS-B / AIS radar & distance)
    public var stationAutoLocateOnLaunch: Bool = true
    public var stationLocationManual: Bool = false
    public var hasStationLocation: Bool = false
    public var stationLatitude: Double = 35.6852
    public var stationLongitude: Double = 139.7528
    public var stationGridLocator: String = "PM95vq"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedDeviceIndex = try c.decodeIfPresent(Int.self, forKey: .selectedDeviceIndex) ?? 0
        selectedDeviceKey = try c.decodeIfPresent(String.self, forKey: .selectedDeviceKey) ?? ""
        radioDeviceKey = try c.decodeIfPresent(String.self, forKey: .radioDeviceKey) ?? ""
        backgroundDeviceKey = try c.decodeIfPresent(String.self, forKey: .backgroundDeviceKey) ?? ""
        biasTeeEnabled = try c.decodeIfPresent(Bool.self, forKey: .biasTeeEnabled) ?? false
        autoGain = try c.decodeIfPresent(Bool.self, forKey: .autoGain) ?? true
        manualGainTenthDb = try c.decodeIfPresent(Int.self, forKey: .manualGainTenthDb) ?? 179
        ppmCorrection = try c.decodeIfPresent(Int.self, forKey: .ppmCorrection) ?? 0
        perDeviceRfProfiles = try c.decodeIfPresent([String: DeviceRfProfile].self, forKey: .perDeviceRfProfiles) ?? [:]
        recordingFormat = try c.decodeIfPresent(RecordingFormat.self, forKey: .recordingFormat) ?? .mp4
        recordingDirectoryPath = try c.decodeIfPresent(String.self, forKey: .recordingDirectoryPath) ?? TsRecorder.defaultDirectory.path
        exportSubtitleSrt = try c.decodeIfPresent(Bool.self, forKey: .exportSubtitleSrt) ?? true
        headlessReservationDefault = try c.decodeIfPresent(Bool.self, forKey: .headlessReservationDefault) ?? true
        showCaptions = try c.decodeIfPresent(Bool.self, forKey: .showCaptions) ?? true
        captionFontSize = try c.decodeIfPresent(Double.self, forKey: .captionFontSize) ?? 20.0
        invertIQ = try c.decodeIfPresent(Bool.self, forKey: .invertIQ) ?? false
        let rawInterp = try c.decodeIfPresent(Int.self, forKey: .videoInterpMode) ?? 1
        videoInterpMode = min(max(rawInterp, 0), 1)
        radioDirectSamplingMode = try c.decodeIfPresent(Int.self, forKey: .radioDirectSamplingMode) ?? 2
        radioUpconverterOffsetHz = try c.decodeIfPresent(Int.self, forKey: .radioUpconverterOffsetHz) ?? 0
        radioStereoEnabled = try c.decodeIfPresent(Bool.self, forKey: .radioStereoEnabled) ?? true
        radioRecordingFormat = try c.decodeIfPresent(RadioAudioFormat.self, forKey: .radioRecordingFormat) ?? .m4a
        radioProgramXmlEnabled = try c.decodeIfPresent(Bool.self, forKey: .radioProgramXmlEnabled) ?? false
        radioProgramAreaId = try c.decodeIfPresent(String.self, forKey: .radioProgramAreaId) ?? "auto"
        stationAutoLocateOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .stationAutoLocateOnLaunch) ?? true
        stationLocationManual = try c.decodeIfPresent(Bool.self, forKey: .stationLocationManual) ?? false
        hasStationLocation = try c.decodeIfPresent(Bool.self, forKey: .hasStationLocation) ?? false
        stationLatitude = try c.decodeIfPresent(Double.self, forKey: .stationLatitude) ?? 35.6852
        stationLongitude = try c.decodeIfPresent(Double.self, forKey: .stationLongitude) ?? 139.7528
        stationGridLocator = try c.decodeIfPresent(String.self, forKey: .stationGridLocator) ?? "PM95vq"
    }

    public var recordingDirectoryURL: URL {
        URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true)
    }

    public func rfProfile(forKey key: String) -> DeviceRfProfile {
        if !key.isEmpty {
            if let exact = perDeviceRfProfiles[key] {
                return exact
            }
            if key.hasPrefix("sn:") {
                let prefix = String(key.prefix(while: { $0 != "#" })) + "#"
                if let match = perDeviceRfProfiles.first(where: { $0.key.hasPrefix(prefix) }) {
                    return match.value
                }
            }
        }
        return DeviceRfProfile(
            autoGain: autoGain,
            manualGainTenthDb: manualGainTenthDb,
            ppmCorrection: ppmCorrection
        )
    }

    public mutating func setRfProfile(_ profile: DeviceRfProfile, forKey key: String) {
        let clamped = DeviceRfProfile(
            autoGain: profile.autoGain,
            manualGainTenthDb: min(max(profile.manualGainTenthDb, 0), 496),
            ppmCorrection: min(max(profile.ppmCorrection, -150), 150)
        )
        if !key.isEmpty {
            perDeviceRfProfiles[key] = clamped
        } else {
            autoGain = clamped.autoGain
            manualGainTenthDb = clamped.manualGainTenthDb
            ppmCorrection = clamped.ppmCorrection
        }
    }

    private static let key = "com.sdrmaster.settings.v1"
    private static let legacyKey = "com.sdr1seg.settings.v1"

    public static func load() -> ReceiverSettings {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode(ReceiverSettings.self, from: data) {
            return decoded
        }
        if let data = UserDefaults.standard.data(forKey: legacyKey),
           let decoded = try? JSONDecoder().decode(ReceiverSettings.self, from: data) {
            decoded.save()
            return decoded
        }
        return ReceiverSettings()
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

public enum ChannelStore {
    public static var fileURL: URL {
        AppStoragePaths.appSupportFile("channels.json")
    }

    public static func load() -> [ChannelEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([ChannelEntry].self, from: data) else {
            return []
        }
        return list.sorted { $0.uhfChannel < $1.uhfChannel }
    }

    public static func save(_ channels: [ChannelEntry]) {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(channels.sorted { $0.uhfChannel < $1.uhfChannel }) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
