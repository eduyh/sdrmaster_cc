import CoreGraphics
import Foundation

public enum DataSection: String, Sendable {
    case data
    case amateur
    case other
}

public enum DataMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case adsb = "adsb"
    case ais = "ais"
    case acars = "acars"
    case vdl2 = "vdl2"
    case aprs = "aprs"
    case dprs = "dprs"
    case sonde = "sonde"
    case meteor = "meteor"
    case wefax = "wefax"
    case navtex = "navtex"
    case ft8 = "ft8"
    case cw = "cw"
    case sstv = "sstv"
    case wspr = "wspr"
    case rtty = "rtty"
    case ism = "ism"
    case airband = "airband"
    case tokusho = "tokusho"
    case marine = "marine"
    case lcr = "lcr"
    case dcr = "dcr"
    case policeDigital = "policeDigital"
    case fireDigital = "fireDigital"
    case railDigital = "railDigital"
    case railAnalog = "railAnalog"
    case scanner = "scanner"

    public var id: String { rawValue }

    public var section: DataSection {
        switch self {
        case .cw, .ft8, .aprs, .dprs, .sstv, .wspr, .rtty: return .amateur
        case .airband, .tokusho, .marine, .lcr, .dcr, .policeDigital, .fireDigital, .railDigital, .railAnalog, .scanner: return .other
        default: return .data
        }
    }

    public var isAmateur: Bool {
        section == .amateur
    }

    public var isOther: Bool {
        section == .other
    }

    public var isUtilRadio: Bool {
        isOther && self != .scanner
    }

    public var isDigitalMonitorOnly: Bool {
        switch self {
        case .lcr, .policeDigital, .fireDigital, .railDigital:
            return true
        default:
            return false
        }
    }

    public static let dataCases: [DataMode] = [.adsb, .acars, .vdl2, .ais, .sonde, .meteor, .wefax, .navtex, .ism]
    public static let amateurCases: [DataMode] = [.cw, .ft8, .aprs, .dprs, .sstv, .wspr, .rtty]
    public static let otherCases: [DataMode] = [.airband, .tokusho, .marine, .lcr, .dcr, .policeDigital, .fireDigital, .railDigital, .railAnalog, .scanner]

    public var displayName: String {
        switch self {
        case .adsb: return "航空機 ADS-B"
        case .ais: return "船舶 AIS"
        case .acars: return "航空機 ACARS"
        case .vdl2: return "航空機 VDL2"
        case .aprs: return "アマチュア無線 APRS"
        case .dprs: return "D-STAR D-PRS"
        case .sonde: return "気象バルーン"
        case .meteor: return "気象衛星 METEOR-M"
        case .wefax: return "気象庁 気象FAX"
        case .navtex: return "海上保安庁 NAVTEX"
        case .ft8: return "デジタル通信 FT8"
        case .cw: return "アマチュア帯 / CW"
        case .sstv: return "画像通信 SSTV"
        case .wspr: return "伝搬ビーコン WSPR"
        case .rtty: return "文字通信 RTTY / PSK31"
        case .ism: return "ISM 帯センサー"
        case .airband: return "エアバンド / ミリタリー"
        case .tokusho: return "特定小電力 (特小)"
        case .marine: return "マリン VHF"
        case .lcr: return "LCR (デジタル小電力)"
        case .dcr: return "DCR (デジタル簡易無線)"
        case .policeDigital: return "警察デジタル"
        case .fireDigital: return "消防デジタル"
        case .railDigital: return "鉄道デジタル"
        case .railAnalog: return "鉄道アナログ"
        case .scanner: return "広帯域パノラマスキャナ"
        }
    }

    public var shortName: String {
        switch self {
        case .adsb: return "ADS-B"
        case .ais: return "AIS"
        case .acars: return "ACARS"
        case .vdl2: return "VDL2"
        case .aprs: return "APRS"
        case .dprs: return "D-PRS"
        case .sonde: return "ゾンデ"
        case .meteor: return "METEOR-M"
        case .wefax: return "気象FAX"
        case .navtex: return "NAVTEX"
        case .ft8: return "FT8"
        case .cw: return "アマチュア/CW"
        case .sstv: return "SSTV"
        case .wspr: return "WSPR"
        case .rtty: return "RTTY/PSK31"
        case .ism: return "ISM"
        case .airband: return "エアバンド"
        case .tokusho: return "特小"
        case .marine: return "マリン"
        case .lcr: return "LCR"
        case .dcr: return "DCR"
        case .policeDigital: return "警察D"
        case .fireDigital: return "消防D"
        case .railDigital: return "鉄道D"
        case .railAnalog: return "鉄道A"
        case .scanner: return "パノラマ"
        }
    }

    public var iconName: String {
        switch self {
        case .adsb: return "airplane"
        case .ais: return "ferry.fill"
        case .acars: return "envelope.badge.fill"
        case .vdl2: return "antenna.radiowaves.left.and.right.circle.fill"
        case .aprs: return "mappin.and.ellipse"
        case .dprs: return "dot.radiowaves.left.and.right"
        case .sonde: return "balloon.fill"
        case .meteor: return "globe.asia.australia.fill"
        case .wefax: return "map.fill"
        case .navtex: return "text.alignleft"
        case .ft8: return "waveform.badge.magnifyingglass"
        case .cw: return "ellipsis.curlybraces"
        case .sstv: return "photo"
        case .wspr: return "antenna.radiowaves.left.and.right"
        case .rtty: return "keyboard"
        case .ism: return "sensor.tag.radiowaves.forward"
        case .airband: return "airplane.circle"
        case .tokusho: return "phone.bubble"
        case .marine: return "water.waves"
        case .lcr: return "antenna.radiowaves.left.and.right"
        case .dcr: return "dot.radiowaves.left.and.right"
        case .policeDigital: return "shield.lefthalf.filled"
        case .fireDigital: return "flame.fill"
        case .railDigital: return "tram.fill"
        case .railAnalog: return "train.side.front.car"
        case .scanner: return "chart.bar.xaxis"
        }
    }

    public var frequencySummary: String {
        switch self {
        case .adsb: return "1090 MHz"
        case .ais: return "161.975 / 162.025 MHz"
        case .acars: return "131.25–131.95 MHz"
        case .vdl2: return "136.65–136.975 MHz"
        case .aprs: return "144.66 / 144.64 MHz"
        case .dprs: return "438.01 MHz / 任意"
        case .sonde: return "403–405 MHz"
        case .meteor: return "137.9 / 137.1 MHz"
        case .wefax: return "3.62 / 7.80 / 13.99 MHz"
        case .navtex: return "424 / 518 kHz"
        case .ft8: return "430.51 / 144 / HF MHz"
        case .cw: return "433 / 145 / HF MHz"
        case .sstv: return "145.8 / 430.8 / HF MHz"
        case .wspr: return "144.49 / 432.3 / HF MHz"
        case .rtty: return "430.5 / 144 / HF MHz"
        case .ism: return "315 / 429 / 433.92 / 920 MHz"
        case .airband: return "118–136 / 225–400 MHz"
        case .tokusho: return "421–422 / 440 MHz"
        case .marine: return "156–162 MHz (NFM)"
        case .lcr: return "142.9 / 146.9 MHz (RF)"
        case .dcr: return "351 MHz 登録局 (97ch)"
        case .policeDigital: return "150 / 350 MHz 帯 (RF)"
        case .fireDigital: return "260–266 MHz 帯 (RF)"
        case .railDigital: return "373 / 365 / 400 MHz 帯 (RF)"
        case .railAnalog: return "373 / 350 / 143 MHz (NFM)"
        case .scanner: return "24–1700 MHz 掃引"
        }
    }

    public var requiresHF: Bool {
        self == .wefax || self == .navtex || self == .ft8 || self == .cw || self == .sstv || self == .wspr || self == .rtty
    }

    public var modeDescription: String {
        switch self {
        case .adsb: return "飛行中の旅客機の便名・高度・速度・GPS位置をリアルタイム受信します。"
        case .ais: return "船舶のMMSI・船名・位置・針路・速度を Ch A/B 同時受信します。"
        case .acars: return "航空機と地上局間のデジタル運航テキストを最大4波同時受信します。"
        case .vdl2: return "次世代航空データリンク VDL Mode 2 (D8PSK 31.5kbps / RS(255,249)) を最大4波同時受信し、ACARS・XID を復調します。"
        case .aprs: return "アマチュア無線の位置情報・気象・メッセージ (1200 AFSK / 9600 G3RUH) を同時受信します。"
        case .dprs: return "D-STAR DV (4800 GMSK) のヘッダ・GPS-A・NMEA・20文字テキストを復調します。"
        case .sonde: return "気象庁などが放球するラジオゾンデ (RS41 / iMS-100) を復調します。"
        case .meteor: return "極軌道気象衛星 METEOR-M2-3/M2-4 の LRPT 72kbps QPSK 画像を復調します。"
        case .wefax: return "気象庁 (JMH) が船舶向けに短波放送する天気図 FAX を描画します。"
        case .navtex: return "海上保安庁の航行警報・気象警報テキスト (SITOR-B) を受信します。"
        case .ft8: return "UTC 15秒スロット同期の弱信号デジタル通信 FT8 (8-GFSK / LDPC) を複数局同時復調します。"
        case .cw: return "欧文・和文モールス符号を狭帯域トーン検出・自動WPM追従でリアルタイム文字化します。"
        case .sstv: return "VIS自動検出対応のアマチュア無線・ISS 画像伝送 (Martin / Scottie / Robot36 / PD120) を描画します。"
        case .wspr: return "UTC 2分スロット同期の超弱信号ビーコン WSPR-2 (K=32 Fano 復号) を受信します。"
        case .rtty: return "古典文字通信 RTTY (ITA2 Baudot) と BPSK31 (Varicode) を復号します。"
        case .ism: return "315 / 429 / 433.92 / 920 MHz 帯の OOK 温湿度センサー・リモコン信号を受信・解析します。"
        case .airband: return "民間・軍用航空無線 (VHF/UHF AM/NFM) を地域・空港プリセットやスキャンで受信します。"
        case .tokusho: return "特定小電力トランシーバー (ARIB STD-T67 12.5 kHz NFM) をチャンネル選択・スキャンで受信します。"
        case .marine: return "国際VHF / マリンVHF (Ch 16 遭難・呼出ほか NFM) を受信・スキャンします。"
        case .lcr: return "デジタル小電力コミュニティ無線 (ARIB STD-T99, 18ch) の電波をスペクトラム＆ウォーターフォールで監視します（音声復調なし）。"
        case .dcr: return "デジタル簡易無線登録局 (ARIB STD-T98, 97ch) の同期・UC・秘話有無などメタデータを復号します。外部 libmbe.dylib 導入時は秘話なし音声の再生に対応（自己責任）。"
        case .policeDigital: return "警察デジタル無線帯の電波状況をスペクトラム＆ウォーターフォールで観測します（暗号化通信の復調・音声出力なし）。"
        case .fireDigital: return "消防・救急デジタル無線 (260 MHz 帯) の電波状況をスペクトラム＆ウォーターフォールで観測します（音声復調なし）。"
        case .railDigital: return "JR・私鉄のデジタル列車無線帯の電波状況をスペクトラム＆ウォーターフォールで観測します（音声復調なし）。"
        case .railAnalog: return "防護無線・入換無線・私鉄アナログ列車無線などを NFM で受信・スキャンします。"
        case .scanner: return "指定した周波数帯を自動掃引し、広帯域スペクトラム・ウォーターフォールとピーク一覧を表示します。"
        }
    }
}

public enum AprsChannelMode: String, CaseIterable, Identifiable, Sendable {
    case dual2m = "dual2m"
    case afsk1200Only = "1200"
    case fsk9600Only = "9600"

    public var id: String { rawValue }
}

public struct DataFreqPreset: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let freqHz: UInt32
    public let isJapanese: Bool
    public let aprsModeRaw: String?

    public init(label: String, freqHz: UInt32, isJapanese: Bool = false, aprsModeRaw: String? = nil) {
        self.id = "\(freqHz)-\(label)"
        self.label = label
        self.freqHz = freqHz
        self.isJapanese = isJapanese
        self.aprsModeRaw = aprsModeRaw
    }

    public static let aprsPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "144.660 + 144.640 MHz (2m 両波同時: 1200 & 9600 bps)", freqHz: 144_660_000, aprsModeRaw: AprsChannelMode.dual2m.rawValue),
        DataFreqPreset(label: "144.390 MHz (北米 · 1200 bps)", freqHz: 144_390_000, aprsModeRaw: AprsChannelMode.afsk1200Only.rawValue),
        DataFreqPreset(label: "144.640 MHz (2m · 9600 bps)", freqHz: 144_640_000, aprsModeRaw: AprsChannelMode.fsk9600Only.rawValue),
        DataFreqPreset(label: "144.660 MHz (2m · 1200 bps)", freqHz: 144_660_000, aprsModeRaw: AprsChannelMode.afsk1200Only.rawValue),
        DataFreqPreset(label: "144.800 MHz (欧州 · 1200 bps)", freqHz: 144_800_000, aprsModeRaw: AprsChannelMode.afsk1200Only.rawValue),
        DataFreqPreset(label: "145.825 MHz (ISS · 1200 bps)", freqHz: 145_825_000, aprsModeRaw: AprsChannelMode.afsk1200Only.rawValue),
        DataFreqPreset(label: "431.040 MHz (70cm · 1200 bps)", freqHz: 431_040_000, aprsModeRaw: AprsChannelMode.afsk1200Only.rawValue),
        DataFreqPreset(label: "431.040 MHz (70cm · 9600 bps)", freqHz: 431_040_000, aprsModeRaw: AprsChannelMode.fsk9600Only.rawValue),
    ]

    public static let dprsPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "438.010 MHz (シンプレックス)", freqHz: 438_010_000),
    ]

    public static let ft8Presets: [DataFreqPreset] = [
        DataFreqPreset(label: "1.840 MHz (160m · DX)", freqHz: 1_840_000),
        DataFreqPreset(label: "1.908 MHz (160m · JA)", freqHz: 1_908_000),
        DataFreqPreset(label: "3.531 MHz (80m · JA)", freqHz: 3_531_000),
        DataFreqPreset(label: "3.573 MHz (80m · DX)", freqHz: 3_573_000),
        DataFreqPreset(label: "7.041 MHz (40m · JA)", freqHz: 7_041_000),
        DataFreqPreset(label: "7.074 MHz (40m)", freqHz: 7_074_000),
        DataFreqPreset(label: "10.136 MHz (30m)", freqHz: 10_136_000),
        DataFreqPreset(label: "14.074 MHz (20m · DX)", freqHz: 14_074_000),
        DataFreqPreset(label: "18.100 MHz (17m)", freqHz: 18_100_000),
        DataFreqPreset(label: "21.074 MHz (15m · DX)", freqHz: 21_074_000),
        DataFreqPreset(label: "24.915 MHz (12m)", freqHz: 24_915_000),
        DataFreqPreset(label: "28.074 MHz (10m · DX)", freqHz: 28_074_000),
        DataFreqPreset(label: "50.313 MHz (6m)", freqHz: 50_313_000),
        DataFreqPreset(label: "50.323 MHz (6m · DX)", freqHz: 50_323_000),
        DataFreqPreset(label: "144.174 MHz (2m · DX)", freqHz: 144_174_000),
        DataFreqPreset(label: "144.460 MHz (2m · JA)", freqHz: 144_460_000),
        DataFreqPreset(label: "430.510 MHz (70cm · JA)", freqHz: 430_510_000),
        DataFreqPreset(label: "432.174 MHz (70cm · DX)", freqHz: 432_174_000),
    ]

    public static let cwPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "7.010 MHz (40m CW)", freqHz: 7_010_000),
        DataFreqPreset(label: "14.025 MHz (20m CW)", freqHz: 14_025_000),
        DataFreqPreset(label: "21.025 MHz (15m CW)", freqHz: 21_025_000),
        DataFreqPreset(label: "50.090 MHz (6m CW)", freqHz: 50_090_000),
        DataFreqPreset(label: "144.050 MHz (2m CW)", freqHz: 144_050_000),
        DataFreqPreset(label: "430.050 MHz (70cm CW)", freqHz: 430_050_000),
    ]

    public static let sondePresets: [DataFreqPreset] = [
        DataFreqPreset(label: "403.000 MHz", freqHz: 403_000_000),
        DataFreqPreset(label: "404.000 MHz", freqHz: 404_000_000),
        DataFreqPreset(label: "404.500 MHz", freqHz: 404_500_000),
        DataFreqPreset(label: "405.000 MHz", freqHz: 405_000_000),
    ]

    public static let meteorPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "METEOR-M2-4 (137.100 MHz)", freqHz: 137_100_000),
        DataFreqPreset(label: "METEOR-M2-3/M2-4 (137.900 MHz)", freqHz: 137_900_000),
    ]

    public static let wefaxPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "JMH 3622.5 kHz (夜間)", freqHz: 3_622_500),
        DataFreqPreset(label: "JMH 7795.0 kHz (標準)", freqHz: 7_795_000),
        DataFreqPreset(label: "JMH 13988.5 kHz (昼間)", freqHz: 13_988_500),
    ]

    public static let navtexPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "424 kHz 日本語 (和文)", freqHz: 424_000, isJapanese: true),
        DataFreqPreset(label: "518 kHz 英語 (国際)", freqHz: 518_000, isJapanese: false),
    ]

    public static let sstvPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "7.171 MHz (40m · LSB)", freqHz: 7_171_000),
        DataFreqPreset(label: "14.230 MHz (20m · USB)", freqHz: 14_230_000),
        DataFreqPreset(label: "21.340 MHz (15m · USB)", freqHz: 21_340_000),
        DataFreqPreset(label: "28.680 MHz (10m · USB)", freqHz: 28_680_000),
        DataFreqPreset(label: "50.550 MHz (6m · USB)", freqHz: 50_550_000),
        DataFreqPreset(label: "144.600 MHz (2m · NFM)", freqHz: 144_600_000),
        DataFreqPreset(label: "145.800 MHz (ISS · NFM / PD120)", freqHz: 145_800_000),
        DataFreqPreset(label: "430.800 MHz (70cm · NFM)", freqHz: 430_800_000),
    ]

    public static let wsprPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "3.5686 MHz (80m)", freqHz: 3_568_600),
        DataFreqPreset(label: "7.0386 MHz (40m)", freqHz: 7_038_600),
        DataFreqPreset(label: "10.1387 MHz (30m)", freqHz: 10_138_700),
        DataFreqPreset(label: "14.0956 MHz (20m)", freqHz: 14_095_600),
        DataFreqPreset(label: "21.0946 MHz (15m)", freqHz: 21_094_600),
        DataFreqPreset(label: "28.1246 MHz (10m)", freqHz: 28_124_600),
        DataFreqPreset(label: "50.2930 MHz (6m)", freqHz: 50_293_000),
        DataFreqPreset(label: "144.4890 MHz (2m)", freqHz: 144_489_000),
        DataFreqPreset(label: "432.3000 MHz (70cm)", freqHz: 432_300_000),
    ]

    public static let rttyPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "7.035 MHz (40m PSK31)", freqHz: 7_035_000),
        DataFreqPreset(label: "7.040 MHz (40m RTTY)", freqHz: 7_040_000),
        DataFreqPreset(label: "14.070 MHz (20m PSK31)", freqHz: 14_070_000),
        DataFreqPreset(label: "14.080 MHz (20m RTTY)", freqHz: 14_080_000),
        DataFreqPreset(label: "21.070 MHz (15m PSK31)", freqHz: 21_070_000),
        DataFreqPreset(label: "21.080 MHz (15m RTTY)", freqHz: 21_080_000),
        DataFreqPreset(label: "28.080 MHz (10m RTTY)", freqHz: 28_080_000),
        DataFreqPreset(label: "28.120 MHz (10m PSK31)", freqHz: 28_120_000),
        DataFreqPreset(label: "50.200 MHz (6m RTTY)", freqHz: 50_200_000),
        DataFreqPreset(label: "144.450 MHz (2m RTTY/PSK)", freqHz: 144_450_000),
        DataFreqPreset(label: "430.500 MHz (70cm RTTY/PSK)", freqHz: 430_500_000),
    ]

    public static let ismPresets: [DataFreqPreset] = [
        DataFreqPreset(label: "315.000 MHz (315 MHz 国内微弱 · リモコン/TPMS)", freqHz: 315_000_000),
        DataFreqPreset(label: "429.200 MHz (429 MHz 特定小電力テレメトリ)", freqHz: 429_200_000),
        DataFreqPreset(label: "433.920 MHz (433 MHz ISM · 温湿度/リモコン)", freqHz: 433_920_000),
        DataFreqPreset(label: "920.600 MHz (920 MHz 国内 ISM / IoT)", freqHz: 920_600_000),
    ]
}

// MARK: - Existing Models

public struct AdsbCprSample: Equatable, Sendable {
    public var latRaw: Int
    public var lonRaw: Int
    public var isOdd: Bool
    public var timestamp: Date

    public init(latRaw: Int, lonRaw: Int, isOdd: Bool, timestamp: Date) {
        self.latRaw = latRaw
        self.lonRaw = lonRaw
        self.isOdd = isOdd
        self.timestamp = timestamp
    }
}

public struct AdsbAircraft: Identifiable, Equatable, Sendable {
    public var id: String { icaoHex }
    public var icaoHex: String
    public var callsign: String = ""
    public var altitudeFt: Int? = nil
    public var speedKt: Double? = nil
    public var headingDeg: Double? = nil
    public var verticalRateFpm: Int? = nil
    public var latitude: Double? = nil
    public var longitude: Double? = nil
    public var signalDbfs: Float = -90
    public var messageCount: Int = 0
    public var lastSeen: Date = Date()
    public var evenCpr: AdsbCprSample? = nil
    public var oddCpr: AdsbCprSample? = nil

    public init(icaoHex: String) {
        self.icaoHex = icaoHex
    }
}

public struct AisVessel: Identifiable, Equatable, Sendable {
    public var id: UInt32 { mmsi }
    public var mmsi: UInt32
    public var name: String = ""
    public var callsign: String = ""
    public var destination: String = ""
    public var shipType: Int = 0
    public var latitude: Double? = nil
    public var longitude: Double? = nil
    public var speedKt: Double? = nil
    public var courseDeg: Double? = nil
    public var headingDeg: Int? = nil
    public var navStatus: Int? = nil
    public var channel: String = "A"
    public var lastSeen: Date = Date()
    public var messageCount: Int = 0

    public init(mmsi: UInt32) {
        self.mmsi = mmsi
    }

    public var shipTypeLabel: String {
        switch shipType {
        case 20...29: return "WIG"
        case 30: return "漁船"
        case 31, 32: return "タグ"
        case 35: return "軍艦"
        case 36: return "ヨット"
        case 37: return "プレジャー"
        case 40...49: return "高速船"
        case 50: return "パイロット"
        case 51: return "救難船"
        case 52: return "曳船"
        case 60...69: return "旅客船"
        case 70...79: return "貨物船"
        case 80...89: return "タンカー"
        default: return shipType > 0 ? "種別\(shipType)" : "-"
        }
    }
}

public enum AcarsRegion: String, CaseIterable, Identifiable, Sendable {
    case japan = "jp"
    case northAmerica = "na"
    case europe = "eu"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .japan: return "日本"
        case .northAmerica: return "北米"
        case .europe: return "欧州"
        }
    }

    public var freqsHz: [UInt32] {
        switch self {
        case .japan: return [131_250_000, 131_450_000, 131_550_000, 131_950_000]
        case .northAmerica: return [130_025_000, 130_450_000, 131_125_000, 131_550_000]
        case .europe: return [131_525_000, 131_725_000, 131_825_000, 131_850_000]
        }
    }

    public var centerFreqHz: UInt32 {
        switch self {
        case .japan: return 131_200_000
        case .northAmerica: return 130_800_000
        case .europe: return 131_300_000
        }
    }

    public var displayCenterHz: UInt32 {
        let f = freqsHz
        return (f[1] + f[2]) / 2
    }
}

public enum Vdl2Region: String, CaseIterable, Identifiable, Sendable {
    case japan = "jp"
    case europe = "eu"
    case northAmerica = "na"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .japan: return "日本 (136.65–136.975)"
        case .europe: return "欧州 (136.725–136.975)"
        case .northAmerica: return "北米 (136.65–136.975)"
        }
    }

    public var freqsHz: [UInt32] {
        switch self {
        case .japan: return [136_650_000, 136_800_000, 136_875_000, 136_975_000]
        case .europe: return [136_725_000, 136_775_000, 136_875_000, 136_975_000]
        case .northAmerica: return [136_650_000, 136_800_000, 136_975_000]
        }
    }

    public var centerFreqHz: UInt32 { 136_825_000 }

    public var displayCenterHz: UInt32 {
        freqsHz.last ?? 136_975_000
    }
}

public enum Vdl2FilterMode: String, CaseIterable, Identifiable, Sendable {
    case acarsOnly = "acars"
    case acarsAndXid = "acars_xid"
    case all = "all"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .acarsOnly: return "ACARSのみ"
        case .acarsAndXid: return "ACARS+XID"
        case .all: return "全フレーム"
        }
    }
}

public struct Vdl2Message: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var freqHz: UInt32
    public var signalDbfs: Float
    public var ppm: Float
    public var srcHex: String
    public var dstHex: String
    public var srcType: String
    public var dstType: String
    public var fromAircraft: Bool
    public var isResponse: Bool
    public var isOnGround: Bool
    public var frameType: String
    public var isAcars: Bool
    public var isXid: Bool
    public var acars: AcarsMessage?
    public var summary: String
    public var rawHexPreview: String

    public init(
        timestamp: Date = Date(),
        freqHz: UInt32,
        signalDbfs: Float,
        ppm: Float,
        srcHex: String,
        dstHex: String,
        srcType: String,
        dstType: String,
        fromAircraft: Bool,
        isResponse: Bool,
        isOnGround: Bool,
        frameType: String,
        isAcars: Bool,
        isXid: Bool,
        acars: AcarsMessage?,
        summary: String,
        rawHexPreview: String
    ) {
        self.timestamp = timestamp
        self.freqHz = freqHz
        self.signalDbfs = signalDbfs
        self.ppm = ppm
        self.srcHex = srcHex
        self.dstHex = dstHex
        self.srcType = srcType
        self.dstType = dstType
        self.fromAircraft = fromAircraft
        self.isResponse = isResponse
        self.isOnGround = isOnGround
        self.frameType = frameType
        self.isAcars = isAcars
        self.isXid = isXid
        self.acars = acars
        self.summary = summary
        self.rawHexPreview = rawHexPreview
    }

    public var freqMHzString: String {
        String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
    }

    public var icaoHex: String {
        fromAircraft ? srcHex : dstHex
    }
}

public struct AcarsMessage: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var freqHz: UInt32
    public var mode: String
    public var registration: String
    public var label: String
    public var labelDescription: String
    public var flightNumber: String
    public var text: String
    public var signalDbfs: Float

    public init(
        timestamp: Date = Date(),
        freqHz: UInt32,
        mode: String,
        registration: String,
        label: String,
        labelDescription: String,
        flightNumber: String,
        text: String,
        signalDbfs: Float
    ) {
        self.timestamp = timestamp
        self.freqHz = freqHz
        self.mode = mode
        self.registration = registration
        self.label = label
        self.labelDescription = labelDescription
        self.flightNumber = flightNumber
        self.text = text
        self.signalDbfs = signalDbfs
    }

    public var freqMHzString: String {
        String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
    }
}

public struct AcarsTextEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var timestamp: Date
    public var freqHz: UInt32
    public var label: String
    public var labelDescription: String
    public var text: String
    public var signalDbfs: Float
    public var repeatCount: Int

    public init(
        id: String,
        timestamp: Date,
        freqHz: UInt32,
        label: String,
        labelDescription: String,
        text: String,
        signalDbfs: Float,
        repeatCount: Int = 1
    ) {
        self.id = id
        self.timestamp = timestamp
        self.freqHz = freqHz
        self.label = label
        self.labelDescription = labelDescription
        self.text = text
        self.signalDbfs = signalDbfs
        self.repeatCount = repeatCount
    }

    public var freqMHzString: String {
        String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
    }
}

public struct AcarsAircraftStack: Identifiable, Equatable, Sendable {
    public var id: String
    public var registration: String
    public var flightNumber: String
    public var lastSeen: Date
    public var lastFreqHz: UInt32
    public var lastSignalDbfs: Float
    public var lastLabel: String
    public var lastLabelDescription: String
    public var totalCount: Int
    public var labelCounts: [String: Int]
    public var textEntries: [AcarsTextEntry]

    public init(
        id: String,
        registration: String,
        flightNumber: String,
        lastSeen: Date,
        lastFreqHz: UInt32,
        lastSignalDbfs: Float,
        lastLabel: String,
        lastLabelDescription: String,
        totalCount: Int = 1,
        labelCounts: [String: Int] = [:],
        textEntries: [AcarsTextEntry] = []
    ) {
        self.id = id
        self.registration = registration
        self.flightNumber = flightNumber
        self.lastSeen = lastSeen
        self.lastFreqHz = lastFreqHz
        self.lastSignalDbfs = lastSignalDbfs
        self.lastLabel = lastLabel
        self.lastLabelDescription = lastLabelDescription
        self.totalCount = totalCount
        self.labelCounts = labelCounts
        self.textEntries = textEntries
    }

    public var lastFreqMHzString: String {
        String(format: "%.3f MHz", Double(lastFreqHz) / 1_000_000.0)
    }
}

// MARK: - APRS Models

public struct AprsStation: Identifiable, Equatable, Sendable {
    public var id: String { callsign }
    public var callsign: String
    public var symbol: String = ""
    public var packetType: String = ""
    public var latitude: Double? = nil
    public var longitude: Double? = nil
    public var altitudeM: Double? = nil
    public var speedKt: Double? = nil
    public var courseDeg: Double? = nil
    public var comment: String = ""
    public var lastBaud: Int = 1200
    public var lastFreqHz: UInt32 = 144_660_000
    public var rssiDbfs: Float = -90
    public var packetCount: Int = 0
    public var lastSeen: Date = Date()
    public var viaIgate: String? = nil

    public init(callsign: String) {
        self.callsign = callsign
    }
}

public struct AprsPacket: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var source: String
    public var destination: String
    public var path: String
    public var info: String
    public var packetType: String
    public var baudRate: Int
    public var freqHz: UInt32
    public var rssiDbfs: Float
    public var latitude: Double?
    public var longitude: Double?
    public var altitudeM: Double?
    public var speedKt: Double?
    public var courseDeg: Double?
    public var symbol: String
    public var comment: String
    public var viaIgate: String?
    public var rawTnc2: String?

    public init(
        timestamp: Date = Date(),
        source: String,
        destination: String,
        path: String,
        info: String,
        packetType: String,
        baudRate: Int,
        freqHz: UInt32,
        rssiDbfs: Float,
        latitude: Double? = nil,
        longitude: Double? = nil,
        altitudeM: Double? = nil,
        speedKt: Double? = nil,
        courseDeg: Double? = nil,
        symbol: String = "",
        comment: String = "",
        viaIgate: String? = nil,
        rawTnc2: String? = nil
    ) {
        self.timestamp = timestamp
        self.source = source
        self.destination = destination
        self.path = path
        self.info = info
        self.packetType = packetType
        self.baudRate = baudRate
        self.freqHz = freqHz
        self.rssiDbfs = rssiDbfs
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeM = altitudeM
        self.speedKt = speedKt
        self.courseDeg = courseDeg
        self.symbol = symbol
        self.comment = comment
        self.viaIgate = viaIgate
        self.rawTnc2 = rawTnc2
    }

    public var tnc2String: String {
        if let rawTnc2 { return rawTnc2 }
        if path.isEmpty {
            return "\(source)>\(destination):\(info)"
        }
        return "\(source)>\(destination),\(path):\(info)"
    }

    public var freqMHzString: String {
        String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
    }
}

// MARK: - D-PRS (D-STAR) Models

public struct DprsHeaderModel: Equatable, Sendable {
    public var myCall: String = ""
    public var myExt: String = ""
    public var yourCall: String = ""
    public var rpt1: String = ""
    public var rpt2: String = ""
    public var rssiDbfs: Float = -90
    public var receivedAt: Date = Date()

    public init(
        myCall: String = "",
        myExt: String = "",
        yourCall: String = "",
        rpt1: String = "",
        rpt2: String = "",
        rssiDbfs: Float = -90,
        receivedAt: Date = Date()
    ) {
        self.myCall = myCall
        self.myExt = myExt
        self.yourCall = yourCall
        self.rpt1 = rpt1
        self.rpt2 = rpt2
        self.rssiDbfs = rssiDbfs
        self.receivedAt = receivedAt
    }

    public var fullMyCall: String {
        myExt.isEmpty ? myCall : "\(myCall)/\(myExt)"
    }
}

public struct DprsStation: Identifiable, Equatable, Sendable {
    public var id: String { callsign }
    public var callsign: String
    public var sourceKind: String = ""
    public var latitude: Double? = nil
    public var longitude: Double? = nil
    public var altitudeM: Double? = nil
    public var speedKt: Double? = nil
    public var courseDeg: Double? = nil
    public var message: String = ""
    public var packetCount: Int = 0
    public var lastSeen: Date = Date()
    public var viaIgate: String? = nil

    public init(callsign: String) {
        self.callsign = callsign
    }
}

public struct DprsEvent: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var kind: String // "HEADER", "GPS-A", "NMEA", "MSG"
    public var callsign: String
    public var text: String
    public var latitude: Double?
    public var longitude: Double?

    public init(
        timestamp: Date = Date(),
        kind: String,
        callsign: String,
        text: String,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.timestamp = timestamp
        self.kind = kind
        self.callsign = callsign
        self.text = text
        self.latitude = latitude
        self.longitude = longitude
    }
}

// MARK: - FT8 Models

public struct Ft8DecodedMessage: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var snrDb: Float
    public var dtSec: Float
    public var freqHz: Float
    public var text: String
    public var callTo: String
    public var callDe: String
    public var extra: String
    public var bandFreqHz: UInt32

    public init(
        timestamp: Date = Date(),
        snrDb: Float,
        dtSec: Float,
        freqHz: Float,
        text: String,
        callTo: String,
        callDe: String,
        extra: String,
        bandFreqHz: UInt32
    ) {
        self.timestamp = timestamp
        self.snrDb = snrDb
        self.dtSec = dtSec
        self.freqHz = freqHz
        self.text = text
        self.callTo = callTo
        self.callDe = callDe
        self.extra = extra
        self.bandFreqHz = bandFreqHz
    }

    public var isCQ: Bool {
        callTo == "CQ" || text.hasPrefix("CQ ")
    }

    private static func isValidGrid4(_ raw: String) -> Bool {
        let g = raw.uppercased()
        guard g.count == 4, g != "RR73" else { return false }
        let chars = Array(g.utf8)
        return (chars[0] >= 65 && chars[0] <= 82)   // A..R
            && (chars[1] >= 65 && chars[1] <= 82)   // A..R
            && (chars[2] >= 48 && chars[2] <= 57)   // 0..9
            && (chars[3] >= 48 && chars[3] <= 57)   // 0..9
    }

    private static func cleanCallsign(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "<> ").union(.whitespacesAndNewlines)).uppercased()
        guard !s.isEmpty, s != "CQ", s != "DE" else { return nil }
        return s
    }

    /// Extracts (senderCallsign, grid4) from standard FT8 messages like:
    /// "CQ JA1ABC PM74", "CQ DX JA1ABC PM74", "JH2XYZ JA1ABC PM74".
    /// Explicitly rejects "RR73" which otherwise matches [A-R]{2}[0-9]{2}.
    public var senderCallsignAndGrid: (callsign: String, grid: String)? {
        if Self.isValidGrid4(extra), let call = Self.cleanCallsign(callDe) {
            return (call, extra.uppercased())
        }
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 3, let last = tokens.last, Self.isValidGrid4(last) else {
            return nil
        }
        let senderToken: String?
        if tokens.count == 3 {
            senderToken = tokens[1]
        } else if tokens.count == 4 && tokens[0].uppercased() == "CQ" {
            senderToken = tokens[2]
        } else {
            senderToken = nil
        }
        guard let rawSender = senderToken, let call = Self.cleanCallsign(rawSender) else {
            return nil
        }
        return (call, last.uppercased())
    }
}

public struct Ft8StatusModel: Equatable, Sendable {
    public var slotProgress: Float = 0
    public var slotSecondsRemaining: Int = 15
    public var isDecoding: Bool = false
    public var totalDecoded: UInt64 = 0
    public var lastSlotDecoded: Int = 0
    public var signalLevel: Float = 0

    public init() {}
}

// MARK: - CW (Morse) Models

// MARK: - CW / Amateur Band Models & External Store

public enum CwRxMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case cwUsb = "cw"
    case usb = "usb"
    case lsb = "lsb"
    case am = "am"
    case nfm = "nfm"
    case wfm = "wfm"
    case c4fm = "c4fm"
    case dv = "dv"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cwUsb: return "CW"
        case .usb: return "USB"
        case .lsb: return "LSB"
        case .am: return "AM"
        case .nfm: return "NFM"
        case .wfm: return "WFM"
        case .c4fm: return "C4FM"
        case .dv: return "DV"
        }
    }

    public var defaultBandwidthHz: Float {
        switch self {
        case .cwUsb, .usb, .lsb: return 2400
        case .am: return 6000
        case .nfm, .c4fm: return 12500
        case .dv: return 6250
        case .wfm: return 110000
        }
    }

    public var defaultStepHz: UInt32 {
        switch self {
        case .cwUsb: return 100
        case .usb, .lsb: return 1000
        case .am: return 5000
        case .nfm, .c4fm: return 20000
        case .dv: return 10000
        case .wfm: return 100000
        }
    }
}

public struct DigitalVoiceEvent: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var protocolName: String // "DV" or "C4FM"
    public var kind: String         // "HEADER", "MSG", "GPS", "YSF", etc.
    public var callsign: String
    public var detail: String

    public init(
        timestamp: Date = Date(),
        protocolName: String,
        kind: String,
        callsign: String,
        detail: String
    ) {
        self.timestamp = timestamp
        self.protocolName = protocolName
        self.kind = kind
        self.callsign = callsign
        self.detail = detail
    }
}

public struct AmateurDigitalState: Equatable, Sendable {
    public var detectedMode: Int = 0 // 0 = Analog, 1 = D-STAR DV, 2 = C4FM (YSF)
    public var dvLocked: Bool = false
    public var ysfLocked: Bool = false
    public var mbeAvailable: Bool = false
    public var mbePath: String = ""
    public var mbeVersion: String = ""

    public var dvHeadersOk: UInt64 = 0
    public var dvVoiceFrames: UInt64 = 0
    public var dvMyCall: String = ""
    public var dvYourCall: String = ""
    public var dvRpt1: String = ""
    public var dvRpt2: String = ""
    public var dvMessage: String = ""
    public var dvHasGps: Bool = false
    public var dvLatDeg: Double = 0
    public var dvLonDeg: Double = 0

    public var ysfFichOk: UInt64 = 0
    public var ysfVoiceFrames: UInt64 = 0
    public var ysfFi: Int = 0
    public var ysfDt: Int = 0
    public var ysfDgId: Int = 0
    public var ysfSrc: String = ""
    public var ysfDest: String = ""
    public var ysfDownlink: String = ""
    public var ysfUplink: String = ""
    public var ysfRadioId: String = ""
    public var ysfHasGps: Bool = false
    public var ysfLatDeg: Double = 0
    public var ysfLonDeg: Double = 0

    public init() {}

    public var detectedModeLabel: String {
        switch detectedMode {
        case 1: return "D-STAR DV"
        case 2: return "C4FM (YSF)"
        default: return "ANALOG NFM"
        }
    }

    public var ysfDtLabel: String {
        switch ysfDt {
        case 0: return "V/D1"
        case 1: return "Data"
        case 2: return "DN (V/D2)"
        case 3: return "VW"
        default: return "-"
        }
    }
}

public struct CwBandPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var freqHz: UInt32
    public var minFreqHz: UInt32
    public var maxFreqHz: UInt32
    public var defaultStepHz: UInt32
    public var rxMode: CwRxMode

    public init(
        id: String,
        label: String,
        freqHz: UInt32,
        minFreqHz: UInt32,
        maxFreqHz: UInt32,
        defaultStepHz: UInt32,
        rxMode: CwRxMode
    ) {
        self.id = id
        self.label = label
        self.freqHz = freqHz
        self.minFreqHz = minFreqHz
        self.maxFreqHz = maxFreqHz
        self.defaultStepHz = defaultStepHz
        self.rxMode = rxMode
    }

    public static let defaultBands: [CwBandPreset] = [
        CwBandPreset(id: "80m-cw", label: "3.510 MHz (80m CW)", freqHz: 3_510_000, minFreqHz: 3_500_000, maxFreqHz: 3_805_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "40m-cw", label: "7.010 MHz (40m CW)", freqHz: 7_010_000, minFreqHz: 7_000_000, maxFreqHz: 7_200_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "40m-lsb", label: "7.080 MHz (40m LSB)", freqHz: 7_080_000, minFreqHz: 7_000_000, maxFreqHz: 7_200_000, defaultStepHz: 1_000, rxMode: .lsb),
        CwBandPreset(id: "20m-cw", label: "14.025 MHz (20m CW · DX)", freqHz: 14_025_000, minFreqHz: 14_000_000, maxFreqHz: 14_350_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "20m-usb", label: "14.200 MHz (20m USB · DX)", freqHz: 14_200_000, minFreqHz: 14_000_000, maxFreqHz: 14_350_000, defaultStepHz: 1_000, rxMode: .usb),
        CwBandPreset(id: "15m-cw", label: "21.025 MHz (15m CW · DX)", freqHz: 21_025_000, minFreqHz: 21_000_000, maxFreqHz: 21_450_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "10m-cw", label: "28.025 MHz (10m CW · DX)", freqHz: 28_025_000, minFreqHz: 28_000_000, maxFreqHz: 29_700_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "6m-cw", label: "50.090 MHz (6m CW)", freqHz: 50_090_000, minFreqHz: 50_000_000, maxFreqHz: 54_000_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "6m-fm", label: "51.000 MHz (6m FM · 呼出)", freqHz: 51_000_000, minFreqHz: 50_000_000, maxFreqHz: 54_000_000, defaultStepHz: 20_000, rxMode: .nfm),
        CwBandPreset(id: "2m-cw", label: "144.050 MHz (2m CW)", freqHz: 144_050_000, minFreqHz: 144_000_000, maxFreqHz: 146_000_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "2m-fm", label: "145.000 MHz (2m FM · 呼出)", freqHz: 145_000_000, minFreqHz: 144_000_000, maxFreqHz: 146_000_000, defaultStepHz: 20_000, rxMode: .nfm),
        CwBandPreset(id: "70cm-cw", label: "430.050 MHz (70cm CW)", freqHz: 430_050_000, minFreqHz: 430_000_000, maxFreqHz: 440_000_000, defaultStepHz: 1_000, rxMode: .cwUsb),
        CwBandPreset(id: "70cm-fm", label: "433.000 MHz (70cm FM · 呼出)", freqHz: 433_000_000, minFreqHz: 430_000_000, maxFreqHz: 440_000_000, defaultStepHz: 20_000, rxMode: .nfm),
    ]
}

public enum CwBandStore {
    public static var fileURL: URL {
        AppStoragePaths.appSupportFile("cw_bands.json")
    }

    public static func load() -> [CwBandPreset] {
        let url = fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            save(CwBandPreset.defaultBands)
            return CwBandPreset.defaultBands
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([CwBandPreset].self, from: data),
              !decoded.isEmpty else {
            return CwBandPreset.defaultBands
        }
        return decoded
    }

    public static func save(_ bands: [CwBandPreset]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(bands) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    public static func resetToDefaults() -> [CwBandPreset] {
        save(CwBandPreset.defaultBands)
        return CwBandPreset.defaultBands
    }
}

public struct CwStatusModel: Equatable, Sendable {
    public var wpm: Float = 20
    public var toneHz: Float = 700
    public var snrDb: Float = 0
    public var keyDown: Bool = false
    public var charsDecoded: UInt64 = 0
    public var signalLevel: Float = 0

    public init() {}
}

// MARK: - Radiosonde / Meteor / WEFAX / NAVTEX Models

public struct RadiosondeReading: Identifiable, Equatable, Sendable {
    public var id: String { serial }
    public var sondeType: String
    public var serial: String
    public var frameNumber: UInt32
    public var hasGps: Bool
    public var latitude: Double
    public var longitude: Double
    public var altitudeM: Double
    public var speedMs: Double
    public var climbMs: Double
    public var hasWx: Bool
    public var tempC: Double
    public var humidityPct: Double
    public var batteryV: Float
    public var freqHz: UInt32
    public var snrDb: Float
    public var timestamp: Date

    public init(
        sondeType: String,
        serial: String,
        frameNumber: UInt32,
        hasGps: Bool,
        latitude: Double,
        longitude: Double,
        altitudeM: Double,
        speedMs: Double,
        climbMs: Double,
        hasWx: Bool,
        tempC: Double,
        humidityPct: Double,
        batteryV: Float,
        freqHz: UInt32,
        snrDb: Float,
        timestamp: Date = Date()
    ) {
        self.sondeType = sondeType
        self.serial = serial
        self.frameNumber = frameNumber
        self.hasGps = hasGps
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeM = altitudeM
        self.speedMs = speedMs
        self.climbMs = climbMs
        self.hasWx = hasWx
        self.tempC = tempC
        self.humidityPct = humidityPct
        self.batteryV = batteryV
        self.freqHz = freqHz
        self.snrDb = snrDb
        self.timestamp = timestamp
    }
}

public struct MeteorTelemetry: Equatable, Sendable {
    public var pllLocked: Bool = false
    public var syncLocked: Bool = false
    public var caduCount: UInt64 = 0
    public var rsOk: UInt64 = 0
    public var rsErr: UInt64 = 0
    public var linesDecoded: UInt64 = 0
    public var snrDb: Float = 0
    public var cfoHz: Float = 0
    public var constellation: [CGPoint] = []

    public init() {}
}

public struct WefaxStatusModel: Equatable, Sendable {
    public var stateCode: Int = 0
    public var linesReceived: Int = 0
    public var signalLevel: Float = 0
    public var apt300Level: Float = 0
    public var apt450Level: Float = 0

    public init() {}

    public var stateLabel: String {
        switch stateCode {
        case 1: return "位相合わせ中"
        case 2: return "受信中"
        default: return "待機中"
        }
    }

    public var isReceivingImage: Bool {
        stateCode == 2
    }
}

public struct NavtexMessage: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var headerCode: String
    public var stationName: String
    public var subjectName: String
    public var body: String
    public var receivedAt: Date
    public var isJapanese: Bool

    public init(
        headerCode: String,
        stationName: String,
        subjectName: String,
        body: String,
        receivedAt: Date = Date(),
        isJapanese: Bool
    ) {
        self.headerCode = headerCode
        self.stationName = stationName
        self.subjectName = subjectName
        self.body = body
        self.receivedAt = receivedAt
        self.isJapanese = isJapanese
    }
}

// MARK: - SSTV Models

public enum SstvFormat: Int, CaseIterable, Identifiable, Sendable {
    case auto = 0
    case martinM1 = 1
    case martinM2 = 2
    case scottieS1 = 3
    case scottieS2 = 4
    case robot36 = 5
    case pd120 = 6

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自動 (VIS検出)"
        case .martinM1: return "Martin M1 (VIS 44)"
        case .martinM2: return "Martin M2 (VIS 40)"
        case .scottieS1: return "Scottie S1 (VIS 60)"
        case .scottieS2: return "Scottie S2 (VIS 56)"
        case .robot36: return "Robot 36 (VIS 8)"
        case .pd120: return "PD120 (VIS 95 / ISS)"
        }
    }
}

public enum SstvRxMod: String, CaseIterable, Identifiable, Sendable {
    case nfm = "NFM"
    case usb = "USB"
    case lsb = "LSB"

    public var id: String { rawValue }

    public static func defaultFor(freqHz: UInt32) -> SstvRxMod {
        if freqHz < 10_000_000 { return .lsb }
        if freqHz < 60_000_000 { return .usb }
        return .nfm
    }
}

public struct SstvStatusModel: Equatable, Sendable {
    public var stateCode: Int = 0
    public var activeMode: SstvFormat = .auto
    public var width: Int = 0
    public var height: Int = 0
    public var currentLine: Int = 0
    public var visCode: Int = 0
    public var instFreqHz: Float = 1900
    public var imagesDecoded: UInt64 = 0

    public init() {}

    public var stateLabel: String {
        switch stateCode {
        case 1: return "リーダー検出"
        case 2: return "VIS 解析中"
        case 3: return "画像受信中"
        default: return "待機中"
        }
    }
}

// MARK: - WSPR Models

public struct WsprSpot: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var snrDb: Float
    public var dtSec: Float
    public var freqHz: Float
    public var callsign: String
    public var grid: String
    public var powerDbm: Int
    public var bandFreqHz: UInt32

    public init(
        timestamp: Date = Date(),
        snrDb: Float,
        dtSec: Float,
        freqHz: Float,
        callsign: String,
        grid: String,
        powerDbm: Int,
        bandFreqHz: UInt32
    ) {
        self.timestamp = timestamp
        self.snrDb = snrDb
        self.dtSec = dtSec
        self.freqHz = freqHz
        self.callsign = callsign
        self.grid = grid
        self.powerDbm = powerDbm
        self.bandFreqHz = bandFreqHz
    }
}

public struct WsprStatusModel: Equatable, Sendable {
    public var slotProgress: Float = 0
    public var slotSecondsRemaining: Int = 120
    public var isDecoding: Bool = false
    public var totalDecoded: UInt64 = 0
    public var lastSlotDecoded: Int = 0
    public var signalLevel: Float = 0

    public init() {}
}

// MARK: - RTTY / BPSK31 Models

public enum RttyPskSubMode: Int, CaseIterable, Identifiable, Sendable {
    case rtty = 0
    case bpsk31 = 1

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .rtty: return "RTTY"
        case .bpsk31: return "BPSK31"
        }
    }
}

public struct RttyPskStatusModel: Equatable, Sendable {
    public var carrierHz: Float = 1500
    public var snrDb: Float = 0
    public var carrierDetected: Bool = false
    public var charsDecoded: UInt64 = 0
    public var signalLevel: Float = 0

    public init() {}
}

// MARK: - ISM Sensor Models

public struct IsmSensorReading: Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var timestamp: Date
    public var protocolName: String
    public var deviceId: String
    public var channel: Int
    public var hasTemp: Bool
    public var tempC: Float
    public var hasHumidity: Bool
    public var humidityPct: Int
    public var batteryOk: Int // -1 unknown, 0 low, 1 ok
    public var stateText: String
    public var rawHex: String
    public var pulseCount: Int
    public var rssiDbfs: Float
    public var freqHz: UInt32

    public init(
        timestamp: Date = Date(),
        protocolName: String,
        deviceId: String,
        channel: Int,
        hasTemp: Bool,
        tempC: Float,
        hasHumidity: Bool,
        humidityPct: Int,
        batteryOk: Int,
        stateText: String,
        rawHex: String,
        pulseCount: Int,
        rssiDbfs: Float,
        freqHz: UInt32
    ) {
        self.timestamp = timestamp
        self.protocolName = protocolName
        self.deviceId = deviceId
        self.channel = channel
        self.hasTemp = hasTemp
        self.tempC = tempC
        self.hasHumidity = hasHumidity
        self.humidityPct = humidityPct
        self.batteryOk = batteryOk
        self.stateText = stateText
        self.rawHex = rawHex
        self.pulseCount = pulseCount
        self.rssiDbfs = rssiDbfs
        self.freqHz = freqHz
    }
}

public struct DcrDecodedState: Equatable, Sendable {
    public var locked: Bool = false
    public var mbeAvailable: Bool = false
    public var mbeVersion: String = ""
    public var mbePath: String = ""
    public var voiceActive: Bool = false
    public var isEncrypted: Bool = false
    public var userCode: Int? = nil
    public var callType: Int = 0
    public var cipherType: Int = 0
    public var messageType: Int = 0
    public var srcId: UInt32 = 0
    public var dstId: UInt32 = 0
    public var framesSynced: UInt64 = 0
    public var sacchOk: UInt64 = 0
    public var voiceFrames: UInt64 = 0
    public var signalDbfs: Float = -90

    public init() {}

    public var userCodeLabel: String {
        guard let uc = userCode, (0...511).contains(uc) else { return "---" }
        return String(format: "%03d", uc)
    }

    public var callTypeLabel: String {
        switch callType {
        case 1: return "一斉・グループ"
        case 2: return "個別"
        case 3: return "データ"
        default: return "-"
        }
    }

    public var cipherLabel: String {
        if !locked && framesSynced == 0 { return "-" }
        switch cipherType {
        case 0: return "平文"
        case 1: return "秘話 ON"
        default: return "暗号"
        }
    }
}

public struct DcrDecodedEvent: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let freqHz: UInt32
    public let userCode: Int?
    public let callTypeLabel: String
    public let isEncrypted: Bool
    public let srcId: UInt32
    public let dstId: UInt32
    public let rssiDbfs: Float
    public let summary: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        freqHz: UInt32,
        userCode: Int?,
        callTypeLabel: String,
        isEncrypted: Bool,
        srcId: UInt32,
        dstId: UInt32,
        rssiDbfs: Float,
        summary: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.freqHz = freqHz
        self.userCode = userCode
        self.callTypeLabel = callTypeLabel
        self.isEncrypted = isEncrypted
        self.srcId = srcId
        self.dstId = dstId
        self.rssiDbfs = rssiDbfs
        self.summary = summary
    }

    public var timeString: String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df.string(from: timestamp)
    }
}

// MARK: - Wideband Panorama Scanner Models

public struct PanoPeakModel: Identifiable, Equatable, Sendable {
    public var id: UInt32 { freqHz }
    public var freqHz: UInt32
    public var powerDb: Float
    public var peakDb: Float
    public var hits: UInt32

    public init(freqHz: UInt32, powerDb: Float, peakDb: Float, hits: UInt32) {
        self.freqHz = freqHz
        self.powerDb = powerDb
        self.peakDb = peakDb
        self.hits = hits
    }

    public var freqMHzString: String {
        String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
    }
}

public struct PanoBandPreset: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let startHz: UInt32
    public let endHz: UInt32

    public init(id: String, label: String, startHz: UInt32, endHz: UInt32) {
        self.id = id
        self.label = label
        self.startHz = startHz
        self.endHz = endHz
    }

    public static let presets: [PanoBandPreset] = [
        PanoBandPreset(id: "fm", label: "FM 放送帯 (76–95 MHz)", startHz: 76_000_000, endHz: 95_000_000),
        PanoBandPreset(id: "air-vhf", label: "エアバンド VHF (118–137 MHz)", startHz: 118_000_000, endHz: 137_000_000),
        PanoBandPreset(id: "2m", label: "144 MHz アマチュア (144–146 MHz)", startHz: 144_000_000, endHz: 146_000_000),
        PanoBandPreset(id: "marine", label: "マリン VHF (156–163 MHz)", startHz: 156_000_000, endHz: 163_000_000),
        PanoBandPreset(id: "air-uhf", label: "ミリタリー UHF (225–400 MHz)", startHz: 225_000_000, endHz: 400_000_000),
        PanoBandPreset(id: "tokusho", label: "特小 / 429 MHz (421–430 MHz)", startHz: 421_000_000, endHz: 430_000_000),
        PanoBandPreset(id: "70cm", label: "430 MHz アマチュア (430–440 MHz)", startHz: 430_000_000, endHz: 440_000_000),
        PanoBandPreset(id: "ism433", label: "433 MHz ISM (432–436 MHz)", startHz: 432_000_000, endHz: 436_000_000),
        PanoBandPreset(id: "ism920", label: "920 MHz 国内 ISM (915–928 MHz)", startHz: 915_000_000, endHz: 928_000_000),
    ]
}
