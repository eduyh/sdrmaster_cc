import Foundation

// MARK: - Airband / Military Band Presets (External Editable JSON)

public struct AirbandChannelPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var region: String
    public var airport: String
    public var role: String
    public var freqHz: UInt32
    public var modulation: String // "am" or "nfm"
    public var isMilitary: Bool

    public init(
        id: String,
        region: String,
        airport: String,
        role: String,
        freqHz: UInt32,
        modulation: String = "am",
        isMilitary: Bool = false
    ) {
        self.id = id
        self.region = region
        self.airport = airport
        self.role = role
        self.freqHz = freqHz
        self.modulation = modulation
        self.isMilitary = isMilitary
    }

    public var rxMode: CwRxMode {
        modulation.lowercased() == "nfm" ? .nfm : .am
    }

    public var freqMHzString: String {
        String(format: "%.3f", Double(freqHz) / 1_000_000.0)
    }

    public static let defaultPresets: [AirbandChannelPreset] = [
        // 関東
        AirbandChannelPreset(id: "rjtt-twr-a", region: "関東", airport: "羽田空港 (RJTT)", role: "TWR (A/C)", freqHz: 118_100_000),
        AirbandChannelPreset(id: "rjtt-twr-b", region: "関東", airport: "羽田空港 (RJTT)", role: "TWR (B)", freqHz: 118_750_000),
        AirbandChannelPreset(id: "rjtt-twr-d", region: "関東", airport: "羽田空港 (RJTT)", role: "TWR (D)", freqHz: 118_575_000),
        AirbandChannelPreset(id: "rjtt-app-1", region: "関東", airport: "羽田空港 (RJTT)", role: "APP", freqHz: 119_100_000),
        AirbandChannelPreset(id: "rjtt-app-2", region: "関東", airport: "羽田空港 (RJTT)", role: "APP", freqHz: 119_700_000),
        AirbandChannelPreset(id: "rjtt-dep", region: "関東", airport: "羽田空港 (RJTT)", role: "DEP", freqHz: 120_800_000),
        AirbandChannelPreset(id: "rjtt-gnd-1", region: "関東", airport: "羽田空港 (RJTT)", role: "GND", freqHz: 121_700_000),
        AirbandChannelPreset(id: "rjtt-gnd-2", region: "関東", airport: "羽田空港 (RJTT)", role: "GND", freqHz: 121_975_000),
        AirbandChannelPreset(id: "rjtt-atis", region: "関東", airport: "羽田空港 (RJTT)", role: "ATIS", freqHz: 128_800_000),
        AirbandChannelPreset(id: "rjaa-twr-a", region: "関東", airport: "成田国際空港 (RJAA)", role: "TWR (A)", freqHz: 118_200_000),
        AirbandChannelPreset(id: "rjaa-twr-b", region: "関東", airport: "成田国際空港 (RJAA)", role: "TWR (B)", freqHz: 118_350_000),
        AirbandChannelPreset(id: "rjaa-app-1", region: "関東", airport: "成田国際空港 (RJAA)", role: "APP", freqHz: 124_400_000),
        AirbandChannelPreset(id: "rjaa-dep", region: "関東", airport: "成田国際空港 (RJAA)", role: "DEP", freqHz: 124_200_000),
        AirbandChannelPreset(id: "rjaa-gnd", region: "関東", airport: "成田国際空港 (RJAA)", role: "GND", freqHz: 121_950_000),
        AirbandChannelPreset(id: "rjaa-atis", region: "関東", airport: "成田国際空港 (RJAA)", role: "ATIS", freqHz: 128_250_000),
        AirbandChannelPreset(id: "rjtf-twr", region: "関東", airport: "調布飛行場 (RJTF)", role: "INFO / FSC", freqHz: 130_800_000),

        // 関西
        AirbandChannelPreset(id: "rjoo-twr", region: "関西", airport: "大阪国際空港・伊丹 (RJOO)", role: "TWR", freqHz: 118_100_000),
        AirbandChannelPreset(id: "rjoo-gnd", region: "関西", airport: "大阪国際空港・伊丹 (RJOO)", role: "GND", freqHz: 121_700_000),
        AirbandChannelPreset(id: "rjoo-del", region: "関西", airport: "大阪国際空港・伊丹 (RJOO)", role: "DEL", freqHz: 118_800_000),
        AirbandChannelPreset(id: "rjoo-app", region: "関西", airport: "大阪国際空港・伊丹 (RJOO)", role: "Kansai APP", freqHz: 125_200_000),
        AirbandChannelPreset(id: "rjoo-dep", region: "関西", airport: "大阪国際空港・伊丹 (RJOO)", role: "Kansai DEP", freqHz: 119_500_000),
        AirbandChannelPreset(id: "rjoo-atis", region: "関西", airport: "大阪国際空港・伊丹 (RJOO)", role: "ATIS", freqHz: 128_600_000),
        AirbandChannelPreset(id: "rjbb-twr-a", region: "関西", airport: "関西国際空港 (RJBB)", role: "TWR (A)", freqHz: 118_200_000),
        AirbandChannelPreset(id: "rjbb-twr-b", region: "関西", airport: "関西国際空港 (RJBB)", role: "TWR (B)", freqHz: 118_050_000),
        AirbandChannelPreset(id: "rjbb-gnd", region: "関西", airport: "関西国際空港 (RJBB)", role: "GND", freqHz: 121_600_000),
        AirbandChannelPreset(id: "rjbb-app", region: "関西", airport: "関西国際空港 (RJBB)", role: "APP", freqHz: 120_850_000),
        AirbandChannelPreset(id: "rjbb-atis", region: "関西", airport: "関西国際空港 (RJBB)", role: "ATIS", freqHz: 127_850_000),
        AirbandChannelPreset(id: "rjbe-twr", region: "関西", airport: "神戸空港 (RJBE)", role: "TWR", freqHz: 118_500_000),
        AirbandChannelPreset(id: "rjbe-gnd", region: "関西", airport: "神戸空港 (RJBE)", role: "GND", freqHz: 121_950_000),
        AirbandChannelPreset(id: "rjbe-atis", region: "関西", airport: "神戸空港 (RJBE)", role: "ATIS", freqHz: 128_050_000),

        // 中部
        AirbandChannelPreset(id: "rjgg-twr", region: "中部", airport: "中部国際空港・セントレア (RJGG)", role: "TWR", freqHz: 118_850_000),
        AirbandChannelPreset(id: "rjgg-gnd", region: "中部", airport: "中部国際空港・セントレア (RJGG)", role: "GND", freqHz: 121_800_000),
        AirbandChannelPreset(id: "rjgg-app", region: "中部", airport: "中部国際空港・セントレア (RJGG)", role: "APP", freqHz: 121_200_000),
        AirbandChannelPreset(id: "rjgg-dep", region: "中部", airport: "中部国際空港・セントレア (RJGG)", role: "DEP", freqHz: 120_000_000),
        AirbandChannelPreset(id: "rjgg-atis", region: "中部", airport: "中部国際空港・セントレア (RJGG)", role: "ATIS", freqHz: 127_075_000),
        AirbandChannelPreset(id: "rjna-twr", region: "中部", airport: "県営名古屋・小牧 (RJNA)", role: "TWR", freqHz: 118_700_000),
        AirbandChannelPreset(id: "rjna-gnd", region: "中部", airport: "県営名古屋・小牧 (RJNA)", role: "GND", freqHz: 121_700_000),
        AirbandChannelPreset(id: "rjna-atis", region: "中部", airport: "県営名古屋・小牧 (RJNA)", role: "ATIS", freqHz: 126_400_000),

        // 北海道・東北
        AirbandChannelPreset(id: "rjcc-twr", region: "北海道・東北", airport: "新千歳空港 (RJCC)", role: "TWR", freqHz: 118_800_000),
        AirbandChannelPreset(id: "rjcc-gnd", region: "北海道・東北", airport: "新千歳空港 (RJCC)", role: "GND", freqHz: 121_600_000),
        AirbandChannelPreset(id: "rjcc-app", region: "北海道・東北", airport: "新千歳空港 (RJCC)", role: "APP", freqHz: 119_100_000),
        AirbandChannelPreset(id: "rjcc-atis", region: "北海道・東北", airport: "新千歳空港 (RJCC)", role: "ATIS", freqHz: 128_600_000),
        AirbandChannelPreset(id: "rjss-twr", region: "北海道・東北", airport: "仙台空港 (RJSS)", role: "TWR", freqHz: 118_700_000),
        AirbandChannelPreset(id: "rjss-gnd", region: "北海道・東北", airport: "仙台空港 (RJSS)", role: "GND", freqHz: 121_700_000),
        AirbandChannelPreset(id: "rjss-app", region: "北海道・東北", airport: "仙台空港 (RJSS)", role: "APP", freqHz: 120_400_000),
        AirbandChannelPreset(id: "rjss-atis", region: "北海道・東北", airport: "仙台空港 (RJSS)", role: "ATIS", freqHz: 126_450_000),

        // 中国・四国
        AirbandChannelPreset(id: "rjoa-twr", region: "中国・四国", airport: "広島空港 (RJOA)", role: "TWR", freqHz: 118_400_000),
        AirbandChannelPreset(id: "rjoa-gnd", region: "中国・四国", airport: "広島空港 (RJOA)", role: "GND", freqHz: 121_700_000),
        AirbandChannelPreset(id: "rjoa-atis", region: "中国・四国", airport: "広島空港 (RJOA)", role: "ATIS", freqHz: 127_250_000),
        AirbandChannelPreset(id: "rjot-twr", region: "中国・四国", airport: "高松空港 (RJOT)", role: "TWR", freqHz: 118_000_000),
        AirbandChannelPreset(id: "rjot-app", region: "中国・四国", airport: "高松空港 (RJOT)", role: "APP", freqHz: 124_500_000),
        AirbandChannelPreset(id: "rjot-atis", region: "中国・四国", airport: "高松空港 (RJOT)", role: "ATIS", freqHz: 126_650_000),

        // 九州・沖縄
        AirbandChannelPreset(id: "rjff-twr", region: "九州・沖縄", airport: "福岡空港 (RJFF)", role: "TWR", freqHz: 118_400_000),
        AirbandChannelPreset(id: "rjff-gnd", region: "九州・沖縄", airport: "福岡空港 (RJFF)", role: "GND", freqHz: 121_700_000),
        AirbandChannelPreset(id: "rjff-app", region: "九州・沖縄", airport: "福岡空港 (RJFF)", role: "APP", freqHz: 119_700_000),
        AirbandChannelPreset(id: "rjff-atis", region: "九州・沖縄", airport: "福岡空港 (RJFF)", role: "ATIS", freqHz: 127_200_000),
        AirbandChannelPreset(id: "roah-twr", region: "九州・沖縄", airport: "那覇空港 / 基地 (ROAH)", role: "TWR (VHF)", freqHz: 118_100_000),
        AirbandChannelPreset(id: "roah-twr-u", region: "九州・沖縄", airport: "那覇空港 / 基地 (ROAH)", role: "TWR (UHF)", freqHz: 236_800_000, isMilitary: true),
        AirbandChannelPreset(id: "roah-gnd", region: "九州・沖縄", airport: "那覇空港 / 基地 (ROAH)", role: "GND", freqHz: 121_800_000),
        AirbandChannelPreset(id: "roah-app", region: "九州・沖縄", airport: "那覇空港 / 基地 (ROAH)", role: "APP", freqHz: 119_100_000),
        AirbandChannelPreset(id: "roah-atis", region: "九州・沖縄", airport: "那覇空港 / 基地 (ROAH)", role: "ATIS", freqHz: 127_800_000),

        // 全国共通
        AirbandChannelPreset(id: "common-guard-v", region: "全国共通", airport: "緊急・共通", role: "航空緊急 (Guard VHF)", freqHz: 121_500_000),
        AirbandChannelPreset(id: "common-guard-u", region: "全国共通", airport: "緊急・共通", role: "軍事緊急 (Guard UHF)", freqHz: 243_000_000, isMilitary: true),
        AirbandChannelPreset(id: "common-a2a", region: "全国共通", airport: "緊急・共通", role: "Air-to-Air", freqHz: 123_450_000),
        AirbandChannelPreset(id: "common-fss", region: "全国共通", airport: "緊急・共通", role: "フライトサービス", freqHz: 122_600_000),

        // ミリタリー (自衛隊・米軍)
        AirbandChannelPreset(id: "rjty-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "横田基地 (RJTY)", role: "TWR (VHF)", freqHz: 122_100_000, isMilitary: true),
        AirbandChannelPreset(id: "rjty-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "横田基地 (RJTY)", role: "TWR (UHF)", freqHz: 315_800_000, isMilitary: true),
        AirbandChannelPreset(id: "rjty-app-v", region: "ミリタリー (自衛隊・米軍)", airport: "横田基地 (RJTY)", role: "APP (VHF)", freqHz: 118_300_000, isMilitary: true),
        AirbandChannelPreset(id: "rjty-app-u", region: "ミリタリー (自衛隊・米軍)", airport: "横田基地 (RJTY)", role: "APP (UHF)", freqHz: 270_800_000, isMilitary: true),
        AirbandChannelPreset(id: "rjty-atis", region: "ミリタリー (自衛隊・米軍)", airport: "横田基地 (RJTY)", role: "ATIS", freqHz: 128_400_000, isMilitary: true),

        AirbandChannelPreset(id: "rjtj-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "入間基地 (RJTJ)", role: "TWR (VHF)", freqHz: 122_050_000, isMilitary: true),
        AirbandChannelPreset(id: "rjtj-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "入間基地 (RJTJ)", role: "TWR (UHF)", freqHz: 236_800_000, isMilitary: true),
        AirbandChannelPreset(id: "rjtj-gnd-u", region: "ミリタリー (自衛隊・米軍)", airport: "入間基地 (RJTJ)", role: "GND (UHF)", freqHz: 275_800_000, isMilitary: true),

        AirbandChannelPreset(id: "rjah-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "百里基地 (RJAH)", role: "TWR (VHF)", freqHz: 120_100_000, isMilitary: true),
        AirbandChannelPreset(id: "rjah-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "百里基地 (RJAH)", role: "TWR (UHF)", freqHz: 236_800_000, isMilitary: true),
        AirbandChannelPreset(id: "rjah-app-u", region: "ミリタリー (自衛隊・米軍)", airport: "百里基地 (RJAH)", role: "APP (UHF)", freqHz: 276_000_000, isMilitary: true),

        AirbandChannelPreset(id: "rjta-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "厚木基地 (RJTA)", role: "TWR (VHF)", freqHz: 126_200_000, isMilitary: true),
        AirbandChannelPreset(id: "rjta-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "厚木基地 (RJTA)", role: "TWR (UHF)", freqHz: 340_200_000, isMilitary: true),
        AirbandChannelPreset(id: "rjta-gnd-u", region: "ミリタリー (自衛隊・米軍)", airport: "厚木基地 (RJTA)", role: "GND (UHF)", freqHz: 336_400_000, isMilitary: true),

        AirbandChannelPreset(id: "rjnk-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "小松基地 (RJNK)", role: "TWR (VHF)", freqHz: 118_250_000, isMilitary: true),
        AirbandChannelPreset(id: "rjnk-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "小松基地 (RJNK)", role: "TWR (UHF)", freqHz: 236_800_000, isMilitary: true),
        AirbandChannelPreset(id: "rjnk-app-u", region: "ミリタリー (自衛隊・米軍)", airport: "小松基地 (RJNK)", role: "APP (UHF)", freqHz: 261_200_000, isMilitary: true),

        AirbandChannelPreset(id: "rjsm-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "三沢基地 (RJSM)", role: "TWR (VHF)", freqHz: 126_200_000, isMilitary: true),
        AirbandChannelPreset(id: "rjsm-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "三沢基地 (RJSM)", role: "TWR (UHF)", freqHz: 315_800_000, isMilitary: true),
        AirbandChannelPreset(id: "rjsm-app-u", region: "ミリタリー (自衛隊・米軍)", airport: "三沢基地 (RJSM)", role: "APP (UHF)", freqHz: 261_200_000, isMilitary: true),

        AirbandChannelPreset(id: "rjfz-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "築城基地 (RJFZ)", role: "TWR (VHF)", freqHz: 126_200_000, isMilitary: true),
        AirbandChannelPreset(id: "rjfz-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "築城基地 (RJFZ)", role: "TWR (UHF)", freqHz: 236_800_000, isMilitary: true),

        AirbandChannelPreset(id: "rjoi-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "岩国基地 (RJOI)", role: "TWR (VHF)", freqHz: 126_200_000, isMilitary: true),
        AirbandChannelPreset(id: "rjoi-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "岩国基地 (RJOI)", role: "TWR (UHF)", freqHz: 360_200_000, isMilitary: true),

        AirbandChannelPreset(id: "rodn-twr-v", region: "ミリタリー (自衛隊・米軍)", airport: "嘉手納基地 (RODN)", role: "TWR (VHF)", freqHz: 126_200_000, isMilitary: true),
        AirbandChannelPreset(id: "rodn-twr-u", region: "ミリタリー (自衛隊・米軍)", airport: "嘉手納基地 (RODN)", role: "TWR (UHF)", freqHz: 236_600_000, isMilitary: true),
        AirbandChannelPreset(id: "rodn-app-u", region: "ミリタリー (自衛隊・米軍)", airport: "嘉手納基地 (RODN)", role: "APP (UHF)", freqHz: 257_800_000, isMilitary: true),
    ]
}

public enum AirbandPresetStore {
    public static var fileURL: URL {
        AppStoragePaths.appSupportFile("airband_presets.json")
    }

    public static func load() -> [AirbandChannelPreset] {
        let url = fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            save(AirbandChannelPreset.defaultPresets)
            return AirbandChannelPreset.defaultPresets
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([AirbandChannelPreset].self, from: data),
              !decoded.isEmpty else {
            return AirbandChannelPreset.defaultPresets
        }
        return decoded
    }

    public static func save(_ presets: [AirbandChannelPreset]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(presets) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    public static func resetToDefaults() -> [AirbandChannelPreset] {
        save(AirbandChannelPreset.defaultPresets)
        return AirbandChannelPreset.defaultPresets
    }
}

// MARK: - Specific Low-Power Radio (特小 / ARIB STD-T67)

public enum TokushoGroup: String, CaseIterable, Identifiable, Sendable {
    case leisureSimplex = "leisure"
    case businessSimplex = "business"
    case repeaterDown = "repeaterDown"
    case repeaterUp = "repeaterUp"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .leisureSimplex: return "レジャー単信 (9ch)"
        case .businessSimplex: return "ビジネス単信 (11ch)"
        case .repeaterDown: return "レピータ下り (27ch)"
        case .repeaterUp: return "レピータ上り (27ch)"
        }
    }
}

public struct TokushoChannel: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let group: TokushoGroup
    public let label: String
    public let freqHz: UInt32

    public init(group: TokushoGroup, label: String, freqHz: UInt32) {
        self.id = "\(group.rawValue)-\(label)"
        self.group = group
        self.label = label
        self.freqHz = freqHz
    }

    public var freqMHzString: String {
        String(format: "%.4f", Double(freqHz) / 1_000_000.0)
    }

    public static func channels(for group: TokushoGroup) -> [TokushoChannel] {
        switch group {
        case .leisureSimplex:
            return (0..<9).map { i in
                TokushoChannel(group: group, label: "L\(i + 1)", freqHz: 422_200_000 + UInt32(i) * 12_500)
            }
        case .businessSimplex:
            return (0..<11).map { i in
                TokushoChannel(group: group, label: "B\(i + 1)", freqHz: 422_050_000 + UInt32(i) * 12_500)
            }
        case .repeaterDown:
            // ARIB STD-T67: L10-L18 (9ch: 421.8125-421.9125) + B12-B29 (18ch: 421.5750-421.7875)
            let b = (0..<18).map { i in
                TokushoChannel(group: group, label: "B\(12 + i)", freqHz: 421_575_000 + UInt32(i) * 12_500)
            }
            let l = (0..<9).map { i in
                TokushoChannel(group: group, label: "L\(10 + i)", freqHz: 421_812_500 + UInt32(i) * 12_500)
            }
            return b + l
        case .repeaterUp:
            // ARIB STD-T67: B12-B29 (18ch: 440.0250-440.2375) + L10-L18 (9ch: 440.2625-440.3625)
            let b = (0..<18).map { i in
                TokushoChannel(group: group, label: "B\(12 + i)", freqHz: 440_025_000 + UInt32(i) * 12_500)
            }
            let l = (0..<9).map { i in
                TokushoChannel(group: group, label: "L\(10 + i)", freqHz: 440_262_500 + UInt32(i) * 12_500)
            }
            return b + l
        }
    }
}

// MARK: - Marine VHF (International VHF)

public struct MarineVhfChannel: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let channel: String
    public let label: String
    public let freqHz: UInt32

    public init(channel: String, label: String, freqHz: UInt32) {
        self.id = "ch-\(channel)"
        self.channel = channel
        self.label = label
        self.freqHz = freqHz
    }

    public var freqMHzString: String {
        String(format: "%.3f", Double(freqHz) / 1_000_000.0)
    }

    public static let defaultChannels: [MarineVhfChannel] = [
        MarineVhfChannel(channel: "16", label: "遭難・緊急・呼出", freqHz: 156_800_000),
        MarineVhfChannel(channel: "06", label: "船舶間安全", freqHz: 156_300_000),
        MarineVhfChannel(channel: "08", label: "船舶間業務", freqHz: 156_400_000),
        MarineVhfChannel(channel: "09", label: "呼出・船舶間", freqHz: 156_450_000),
        MarineVhfChannel(channel: "10", label: "港務・安全", freqHz: 156_500_000),
        MarineVhfChannel(channel: "11", label: "港務・水先", freqHz: 156_550_000),
        MarineVhfChannel(channel: "12", label: "港務・VTS", freqHz: 156_600_000),
        MarineVhfChannel(channel: "13", label: "航行安全 (B2B)", freqHz: 156_650_000),
        MarineVhfChannel(channel: "14", label: "港務・VTS", freqHz: 156_700_000),
        MarineVhfChannel(channel: "15", label: "船内・船舶間", freqHz: 156_750_000),
        MarineVhfChannel(channel: "17", label: "船内・港務", freqHz: 156_850_000),
        MarineVhfChannel(channel: "67", label: "船舶間安全", freqHz: 156_375_000),
        MarineVhfChannel(channel: "68", label: "船舶間・港務", freqHz: 156_425_000),
        MarineVhfChannel(channel: "69", label: "港務・業務", freqHz: 156_475_000),
        MarineVhfChannel(channel: "70", label: "DSC (デジタル)", freqHz: 156_525_000),
        MarineVhfChannel(channel: "71", label: "港務・業務", freqHz: 156_575_000),
        MarineVhfChannel(channel: "72", label: "船舶間連絡", freqHz: 156_625_000),
        MarineVhfChannel(channel: "73", label: "港務・安全", freqHz: 156_675_000),
        MarineVhfChannel(channel: "74", label: "港務・業務", freqHz: 156_725_000),
        MarineVhfChannel(channel: "77", label: "船舶間連絡", freqHz: 156_875_000),
        MarineVhfChannel(channel: "01", label: "海岸局下り", freqHz: 160_650_000),
        MarineVhfChannel(channel: "24", label: "海岸局下り", freqHz: 161_800_000),
        MarineVhfChannel(channel: "26", label: "海岸局下り", freqHz: 161_900_000),
        MarineVhfChannel(channel: "27", label: "海岸局下り", freqHz: 161_950_000),
        MarineVhfChannel(channel: "28", label: "海岸局下り", freqHz: 162_000_000),
    ]
}

// MARK: - LCR (デジタル小電力コミュニティ無線 / ARIB STD-T99, 18ch)

public enum LcrGroup: String, CaseIterable, Identifiable, Sendable {
    case band142 = "band142"
    case band146 = "band146"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .band142: return "A群 1–9ch (142 MHz帯)"
        case .band146: return "B群 10–18ch (146 MHz帯)"
        }
    }
}

public struct LcrChannel: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let group: LcrGroup
    public let number: Int
    public let freqHz: UInt32
    public let note: String

    public init(group: LcrGroup, number: Int, freqHz: UInt32, note: String = "") {
        self.id = "lcr-\(number)"
        self.group = group
        self.number = number
        self.freqHz = freqHz
        self.note = note
    }

    public var label: String {
        note.isEmpty ? "ch\(number)" : "ch\(number) (\(note))"
    }

    public var freqMHzString: String {
        String(format: "%.6f", Double(freqHz) / 1_000_000.0)
    }

    public static func channels(for group: LcrGroup) -> [LcrChannel] {
        switch group {
        case .band142:
            return (0..<9).map { i in
                LcrChannel(group: group, number: 1 + i, freqHz: 142_934_375 + UInt32(i) * 6_250)
            }
        case .band146:
            return (0..<9).map { i in
                let ch = 10 + i
                return LcrChannel(
                    group: group,
                    number: ch,
                    freqHz: 146_934_375 + UInt32(i) * 6_250,
                    note: ch == 18 ? "呼出" : ""
                )
            }
        }
    }

    public static var allChannels: [LcrChannel] {
        LcrGroup.allCases.flatMap { channels(for: $0) }
    }
}

// MARK: - DCR (デジタル簡易無線 登録局 / ARIB STD-T98, 令和5年増波 97ch)

public enum DcrGroup: String, CaseIterable, Identifiable, Sendable {
    case terrestrialBase = "base30"
    case terrestrialLowExt = "lowExt12"
    case terrestrialHighExt = "highExt40"
    case sky = "sky15"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .terrestrialBase: return "地上 1–30ch (3R 従来)"
        case .terrestrialLowExt: return "地上 31–42ch (増波・下側)"
        case .terrestrialHighExt: return "地上 43–82ch (増波・上側)"
        case .sky: return "上空 S1–S15 (3S / 3U)"
        }
    }
}

public struct DcrChannel: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let group: DcrGroup
    public let label: String
    public let freqHz: UInt32
    public let note: String

    public init(group: DcrGroup, label: String, freqHz: UInt32, note: String = "") {
        self.id = "dcr-\(group.rawValue)-\(label)"
        self.group = group
        self.label = label
        self.freqHz = freqHz
        self.note = note
    }

    public var displayLabel: String {
        note.isEmpty ? label : "\(label) (\(note))"
    }

    public var freqMHzString: String {
        String(format: "%.5f", Double(freqHz) / 1_000_000.0)
    }

    public static func channels(for group: DcrGroup) -> [DcrChannel] {
        switch group {
        case .terrestrialBase:
            return (0..<30).map { i in
                let ch = 1 + i
                return DcrChannel(
                    group: group,
                    label: "ch\(ch)",
                    freqHz: 351_200_000 + UInt32(i) * 6_250,
                    note: ch == 15 ? "呼出" : ""
                )
            }
        case .terrestrialLowExt:
            return (0..<12).map { i in
                DcrChannel(
                    group: group,
                    label: "ch\(31 + i)",
                    freqHz: 351_031_250 + UInt32(i) * 6_250
                )
            }
        case .terrestrialHighExt:
            return (0..<40).map { i in
                DcrChannel(
                    group: group,
                    label: "ch\(43 + i)",
                    freqHz: 351_387_500 + UInt32(i) * 6_250
                )
            }
        case .sky:
            let baseSky = (0..<5).map { i in
                DcrChannel(
                    group: group,
                    label: "S\(1 + i)",
                    freqHz: 351_168_750 + UInt32(i) * 6_250,
                    note: "3S"
                )
            }
            let extSky = (0..<10).map { i in
                DcrChannel(
                    group: group,
                    label: "S\(6 + i)",
                    freqHz: 351_106_250 + UInt32(i) * 6_250,
                    note: "3U"
                )
            }
            return baseSky + extSky
        }
    }

    public static var allChannels: [DcrChannel] {
        DcrGroup.allCases.flatMap { channels(for: $0) }
    }
}

// MARK: - RF Monitor Band Presets (警察デジタル / 消防デジタル / 鉄道デジタル / 鉄道アナログ)

public struct RfMonitorBandPreset: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let detail: String
    public let centerFreqHz: UInt32
    public let minFreqHz: UInt32
    public let maxFreqHz: UInt32
    public let stepHz: UInt32

    public init(
        id: String,
        label: String,
        detail: String,
        centerFreqHz: UInt32,
        minFreqHz: UInt32,
        maxFreqHz: UInt32,
        stepHz: UInt32
    ) {
        self.id = id
        self.label = label
        self.detail = detail
        self.centerFreqHz = centerFreqHz
        self.minFreqHz = minFreqHz
        self.maxFreqHz = maxFreqHz
        self.stepHz = stepHz
    }

    public var rangeString: String {
        String(format: "%.1f–%.1f MHz", Double(minFreqHz) / 1_000_000.0, Double(maxFreqHz) / 1_000_000.0)
    }

    public static let policeDigitalBands: [RfMonitorBandPreset] = [
        RfMonitorBandPreset(
            id: "police-350",
            label: "350 MHz帯 (署活系)",
            detail: "348–355 MHz 地域警察デジタル署活系",
            centerFreqHz: 350_000_000,
            minFreqHz: 348_000_000,
            maxFreqHz: 355_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "police-150",
            label: "150 MHz帯 (移動系)",
            detail: "146–162 MHz 移動・車載系",
            centerFreqHz: 154_000_000,
            minFreqHz: 146_000_000,
            maxFreqHz: 162_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "police-360",
            label: "360–390 MHz帯 (広域系)",
            detail: "360–390 MHz 広域・各種業務帯",
            centerFreqHz: 370_000_000,
            minFreqHz: 360_000_000,
            maxFreqHz: 390_000_000,
            stepHz: 6_250
        ),
    ]

    public static let fireDigitalBands: [RfMonitorBandPreset] = [
        RfMonitorBandPreset(
            id: "fire-260-all",
            label: "260 MHz帯 全体 (260–266 MHz)",
            detail: "消防・救急デジタル無線 全帯域",
            centerFreqHz: 263_000_000,
            minFreqHz: 260_000_000,
            maxFreqHz: 266_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "fire-260-262",
            label: "260–262 MHz (市町村・移動系)",
            detail: "活動波・移動局送信など",
            centerFreqHz: 261_000_000,
            minFreqHz: 260_000_000,
            maxFreqHz: 262_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "fire-262-264",
            label: "262–264 MHz (主運用・活動波)",
            detail: "各消防本部の主運用・活動波帯",
            centerFreqHz: 263_000_000,
            minFreqHz: 262_000_000,
            maxFreqHz: 264_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "fire-264-266",
            label: "264–266 MHz (全国共通・広域)",
            detail: "全国共通波・広域応援・統制波帯",
            centerFreqHz: 265_000_000,
            minFreqHz: 264_000_000,
            maxFreqHz: 266_000_000,
            stepHz: 6_250
        ),
    ]

    public static let railDigitalBands: [RfMonitorBandPreset] = [
        RfMonitorBandPreset(
            id: "rail-d-373",
            label: "JR 在来線デジタル (373 MHz帯)",
            detail: "373–374 MHz 帯",
            centerFreqHz: 373_500_000,
            minFreqHz: 373_000_000,
            maxFreqHz: 374_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "rail-d-365",
            label: "JR 在来線デジタル (365 MHz帯)",
            detail: "365–366 MHz 帯",
            centerFreqHz: 365_500_000,
            minFreqHz: 365_000_000,
            maxFreqHz: 366_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "rail-d-vhf",
            label: "私鉄デジタル VHF帯 (142–155 MHz)",
            detail: "142–155 MHz 私鉄 VHF 帯",
            centerFreqHz: 148_000_000,
            minFreqHz: 142_000_000,
            maxFreqHz: 155_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "rail-d-uhf",
            label: "私鉄デジタル UHF帯 (350–375 MHz)",
            detail: "350–375 MHz 私鉄 UHF 帯",
            centerFreqHz: 362_000_000,
            minFreqHz: 350_000_000,
            maxFreqHz: 375_000_000,
            stepHz: 6_250
        ),
        RfMonitorBandPreset(
            id: "rail-d-lcx",
            label: "新幹線デジタル / LCX (400–420 MHz)",
            detail: "400–420 MHz 帯",
            centerFreqHz: 413_000_000,
            minFreqHz: 400_000_000,
            maxFreqHz: 420_000_000,
            stepHz: 12_500
        ),
    ]

    public static let railAnalogBands: [RfMonitorBandPreset] = [
        RfMonitorBandPreset(
            id: "rail-a-373",
            label: "JR 防護・在来線 373 MHz帯",
            detail: "373–374 MHz 列車防護・在来線",
            centerFreqHz: 373_275_000,
            minFreqHz: 373_000_000,
            maxFreqHz: 374_000_000,
            stepHz: 12_500
        ),
        RfMonitorBandPreset(
            id: "rail-a-350",
            label: "JR 入換・構内 350 MHz帯",
            detail: "350–355 MHz 入換・作業連絡",
            centerFreqHz: 350_100_000,
            minFreqHz: 350_000_000,
            maxFreqHz: 355_000_000,
            stepHz: 12_500
        ),
        RfMonitorBandPreset(
            id: "rail-a-vhf",
            label: "JR 業務・連絡 VHF帯 (143–149 MHz)",
            detail: "143–149 MHz 乗務員・業務連絡",
            centerFreqHz: 143_540_000,
            minFreqHz: 143_000_000,
            maxFreqHz: 149_000_000,
            stepHz: 12_500
        ),
        RfMonitorBandPreset(
            id: "rail-a-pvt-v",
            label: "私鉄アナログ VHF帯 (142–154 MHz)",
            detail: "142–154 MHz 私鉄列車・連絡",
            centerFreqHz: 150_730_000,
            minFreqHz: 142_000_000,
            maxFreqHz: 154_000_000,
            stepHz: 12_500
        ),
        RfMonitorBandPreset(
            id: "rail-a-pvt-u",
            label: "私鉄アナログ UHF帯 (400–468 MHz)",
            detail: "400–468 MHz 私鉄・構内業務",
            centerFreqHz: 414_650_000,
            minFreqHz: 400_000_000,
            maxFreqHz: 468_000_000,
            stepHz: 12_500
        ),
    ]
}

// MARK: - Rail Analog Representative Channels (NFM)

public struct RailAnalogChannel: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let category: String
    public let freqHz: UInt32

    public init(id: String, label: String, category: String, freqHz: UInt32) {
        self.id = id
        self.label = label
        self.category = category
        self.freqHz = freqHz
    }

    public var freqMHzString: String {
        String(format: "%.4f", Double(freqHz) / 1_000_000.0)
    }

    public static let defaultChannels: [RailAnalogChannel] = [
        RailAnalogChannel(id: "jr-guard-a", label: "JR 防護無線 (A)", category: "防護", freqHz: 373_275_000),
        RailAnalogChannel(id: "jr-guard-b", label: "JR 防護無線 (B)", category: "防護", freqHz: 373_425_000),
        RailAnalogChannel(id: "jr-shunt-1", label: "JR 入換 1", category: "入換", freqHz: 350_100_000),
        RailAnalogChannel(id: "jr-shunt-2", label: "JR 入換 2", category: "入換", freqHz: 350_200_000),
        RailAnalogChannel(id: "jr-shunt-3", label: "JR 入換 3", category: "入換", freqHz: 350_300_000),
        RailAnalogChannel(id: "jr-shunt-4", label: "JR 入換 4", category: "入換", freqHz: 350_400_000),
        RailAnalogChannel(id: "jr-work-1", label: "JR 作業連絡 1", category: "連絡", freqHz: 354_100_000),
        RailAnalogChannel(id: "jr-work-2", label: "JR 作業連絡 2", category: "連絡", freqHz: 354_200_000),
        RailAnalogChannel(id: "jr-vhf-1", label: "JR 乗務員 VHF 1", category: "VHF", freqHz: 143_540_000),
        RailAnalogChannel(id: "jr-vhf-2", label: "JR 乗務員 VHF 2", category: "VHF", freqHz: 143_820_000),
        RailAnalogChannel(id: "pvt-guard-1", label: "私鉄防護 1", category: "私鉄", freqHz: 373_225_000),
        RailAnalogChannel(id: "pvt-guard-2", label: "私鉄防護 2", category: "私鉄", freqHz: 373_325_000),
    ]
}
