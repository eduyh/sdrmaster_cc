import Foundation

public struct AviationIdentity: Equatable, Sendable {
    public let flag: String
    public let countryName: String
    public let airlineName: String?
    public let isGroundStation: Bool

    public init(flag: String, countryName: String, airlineName: String? = nil, isGroundStation: Bool = false) {
        self.flag = flag
        self.countryName = countryName
        self.airlineName = airlineName
        self.isGroundStation = isGroundStation
    }

    public static let unknown = AviationIdentity(flag: "", countryName: "", airlineName: nil, isGroundStation: false)

    public var displayDetail: String {
        if let airline = airlineName, !airline.isEmpty {
            return airline
        }
        return countryName
    }

    public var tooltipText: String {
        if let airline = airlineName, !airline.isEmpty {
            return countryName.isEmpty ? airline : "\(countryName) · \(airline)"
        }
        return countryName
    }
}

public enum AviationLookup {
    private struct AirlineInfo: Sendable {
        let flag: String
        let country: String
        let name: String
    }

    private struct CountryInfo: Sendable {
        let flag: String
        let name: String
    }

    // MARK: - Public API

    public static func resolveAdsb(icaoHex: String, callsign: String) -> AviationIdentity {
        let cs = callsign.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hexCountry = lookupIcaoHex(icaoHex)

        if let airline = lookupAirlineIcao(cs) {
            return AviationIdentity(
                flag: airline.flag.isEmpty ? (hexCountry?.flag ?? "") : airline.flag,
                countryName: airline.country.isEmpty ? (hexCountry?.name ?? "") : airline.country,
                airlineName: airline.name
            )
        }
        if let c = hexCountry {
            return AviationIdentity(flag: c.flag, countryName: c.name, airlineName: nil)
        }
        return .unknown
    }

    public static func resolveAcars(registration: String, flightNumber: String, label: String) -> AviationIdentity {
        let reg = registration.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let flt = flightNumber.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let lbl = label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        if lbl == "SQ" || reg == "GROUND" {
            return AviationIdentity(flag: "📡", countryName: "地上局", airlineName: nil, isGroundStation: true)
        }

        let regCountry = lookupRegistration(reg)
        let airline = lookupAirlineIata(flt) ?? lookupAirlineIcao(flt)

        if let airline {
            return AviationIdentity(
                flag: airline.flag.isEmpty ? (regCountry?.flag ?? "") : airline.flag,
                countryName: airline.country.isEmpty ? (regCountry?.name ?? "") : airline.country,
                airlineName: airline.name
            )
        }
        if let c = regCountry {
            return AviationIdentity(flag: c.flag, countryName: c.name, airlineName: nil)
        }
        return .unknown
    }

    // MARK: - ICAO 24-bit Address Ranges

    private static let icaoRanges: [(start: UInt32, end: UInt32, flag: String, country: String)] = [
        (0x840000, 0x87FFFF, "🇯🇵", "日本"),
        (0xA00000, 0xAFFFFF, "🇺🇸", "アメリカ"),
        (0x718000, 0x71FFFF, "🇰🇷", "韓国"),
        (0x899000, 0x8993FF, "🇹🇼", "台湾"),
        (0x780000, 0x7BFFFF, "🇨🇳", "中国"),
        (0x7C0000, 0x7FFFFF, "🇦🇺", "オーストラリア"),
        (0xC80000, 0xC87FFF, "🇳🇿", "ニュージーランド"),
        (0xC00000, 0xC3FFFF, "🇨🇦", "カナダ"),
        (0x768000, 0x76FFFF, "🇸🇬", "シンガポール"),
        (0x880000, 0x887FFF, "🇹🇭", "タイ"),
        (0x888000, 0x88FFFF, "🇻🇳", "ベトナム"),
        (0x758000, 0x75FFFF, "🇵🇭", "フィリピン"),
        (0x750000, 0x757FFF, "🇲🇾", "マレーシア"),
        (0x8A0000, 0x8A7FFF, "🇮🇩", "インドネシア"),
        (0x800000, 0x83FFFF, "🇮🇳", "インド"),
        (0x896000, 0x896FFF, "🇦🇪", "UAE"),
        (0x06A000, 0x06A3FF, "🇶🇦", "カタール"),
        (0x4B8000, 0x4BFFFF, "🇹🇷", "トルコ"),
        (0x400000, 0x43FFFF, "🇬🇧", "イギリス"),
        (0x380000, 0x3BFFFF, "🇫🇷", "フランス"),
        (0x3C0000, 0x3FFFFF, "🇩🇪", "ドイツ"),
        (0x480000, 0x487FFF, "🇳🇱", "オランダ"),
        (0x460000, 0x467FFF, "🇫🇮", "フィンランド"),
        (0x4B0000, 0x4B7FFF, "🇨🇭", "スイス"),
        (0x440000, 0x447FFF, "🇦🇹", "オーストリア"),
        (0x4CA000, 0x4CAFFF, "🇮🇪", "アイルランド"),
        (0x340000, 0x37FFFF, "🇪🇸", "スペイン"),
        (0x300000, 0x33FFFF, "🇮🇹", "イタリア"),
        (0x488000, 0x48FFFF, "🇵🇱", "ポーランド"),
        (0x4A8000, 0x4AFFFF, "🇸🇪", "スウェーデン"),
        (0x478000, 0x47FFFF, "🇳🇴", "ノルウェー"),
        (0x458000, 0x45FFFF, "🇩🇰", "デンマーク"),
        (0x4D0000, 0x4D03FF, "🇱🇺", "ルクセンブルク"),
        (0x448000, 0x44FFFF, "🇧🇪", "ベルギー"),
        (0x490000, 0x497FFF, "🇵🇹", "ポルトガル"),
        (0x682000, 0x6823FF, "🇲🇳", "モンゴル"),
        (0x895000, 0x8953FF, "🇧🇳", "ブルネイ"),
        (0x0D0000, 0x0D7FFF, "🇲🇽", "メキシコ"),
        (0x040000, 0x040FFF, "🇪🇹", "エチオピア"),
        (0x710000, 0x717FFF, "🇸🇦", "サウジアラビア"),
        (0x100000, 0x1FFFFF, "🇷🇺", "ロシア"),
    ]

    private static func lookupIcaoHex(_ hex: String) -> CountryInfo? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleaned.isEmpty, let addr = UInt32(cleaned, radix: 16) else { return nil }
        for r in icaoRanges where addr >= r.start && addr <= r.end {
            return CountryInfo(flag: r.flag, name: r.country)
        }
        return nil
    }

    // MARK: - ICAO 3-Letter Airline Codes (ADS-B callsigns)

    private static let icaoAirlines: [String: AirlineInfo] = [
        // Japan
        "ANA": .init(flag: "🇯🇵", country: "日本", name: "全日空"),
        "JAL": .init(flag: "🇯🇵", country: "日本", name: "日本航空"),
        "APJ": .init(flag: "🇯🇵", country: "日本", name: "ピーチ"),
        "JJP": .init(flag: "🇯🇵", country: "日本", name: "ジェットスター・ジャパン"),
        "SKY": .init(flag: "🇯🇵", country: "日本", name: "スカイマーク"),
        "SFJ": .init(flag: "🇯🇵", country: "日本", name: "スターフライヤー"),
        "ADO": .init(flag: "🇯🇵", country: "日本", name: "AIRDO"),
        "SNJ": .init(flag: "🇯🇵", country: "日本", name: "ソラシドエア"),
        "SJO": .init(flag: "🇯🇵", country: "日本", name: "スプリング・ジャパン"),
        "TZP": .init(flag: "🇯🇵", country: "日本", name: "ZIPAIR"),
        "AKX": .init(flag: "🇯🇵", country: "日本", name: "ANAウイングス"),
        "AJX": .init(flag: "🇯🇵", country: "日本", name: "エアージャパン"),
        "JTA": .init(flag: "🇯🇵", country: "日本", name: "日本トランスオーシャン"),
        "RAC": .init(flag: "🇯🇵", country: "日本", name: "琉球エアーコミューター"),
        "JAC": .init(flag: "🇯🇵", country: "日本", name: "日本エアコミューター"),
        "IBX": .init(flag: "🇯🇵", country: "日本", name: "IBEXエアラインズ"),
        "FDA": .init(flag: "🇯🇵", country: "日本", name: "フジドリームエアラインズ"),
        "ORC": .init(flag: "🇯🇵", country: "日本", name: "オリエンタルエアブリッジ"),
        "AHX": .init(flag: "🇯🇵", country: "日本", name: "天草エアライン"),
        "NCA": .init(flag: "🇯🇵", country: "日本", name: "日本貨物航空"),
        "JLB": .init(flag: "🇯🇵", country: "日本", name: "J-AIR"),
        "JCG": .init(flag: "🇯🇵", country: "日本", name: "海上保安庁"),
        "JF":  .init(flag: "🇯🇵", country: "日本", name: "航空自衛隊"),
        // South Korea
        "KAL": .init(flag: "🇰🇷", country: "韓国", name: "大韓航空"),
        "AAR": .init(flag: "🇰🇷", country: "韓国", name: "アシアナ航空"),
        "JJA": .init(flag: "🇰🇷", country: "韓国", name: "チェジュ航空"),
        "JNA": .init(flag: "🇰🇷", country: "韓国", name: "ジンエアー"),
        "TWB": .init(flag: "🇰🇷", country: "韓国", name: "ティーウェイ航空"),
        "ABL": .init(flag: "🇰🇷", country: "韓国", name: "エアプサン"),
        "ESR": .init(flag: "🇰🇷", country: "韓国", name: "イースター航空"),
        "ASV": .init(flag: "🇰🇷", country: "韓国", name: "エアソウル"),
        "APZ": .init(flag: "🇰🇷", country: "韓国", name: "エアプレミア"),
        "AIH": .init(flag: "🇰🇷", country: "韓国", name: "エアインチョン"),
        // Hong Kong & Macau
        "CPA": .init(flag: "🇭🇰", country: "香港", name: "キャセイパシフィック"),
        "CRK": .init(flag: "🇭🇰", country: "香港", name: "香港航空"),
        "HKE": .init(flag: "🇭🇰", country: "香港", name: "香港エクスプレス"),
        "AHK": .init(flag: "🇭🇰", country: "香港", name: "エアホンコン"),
        "AMU": .init(flag: "🇲🇴", country: "マカオ", name: "マカオ航空"),
        // Taiwan
        "CAL": .init(flag: "🇹🇼", country: "台湾", name: "チャイナエアライン"),
        "EVA": .init(flag: "🇹🇼", country: "台湾", name: "エバー航空"),
        "SJX": .init(flag: "🇹🇼", country: "台湾", name: "スターラックス航空"),
        "TTW": .init(flag: "🇹🇼", country: "台湾", name: "タイガーエア台湾"),
        "MDA": .init(flag: "🇹🇼", country: "台湾", name: "マンダリン航空"),
        "UIA": .init(flag: "🇹🇼", country: "台湾", name: "ユニー航空"),
        // China
        "CCA": .init(flag: "🇨🇳", country: "中国", name: "中国国際航空"),
        "CES": .init(flag: "🇨🇳", country: "中国", name: "中国東方航空"),
        "CSN": .init(flag: "🇨🇳", country: "中国", name: "中国南方航空"),
        "CHH": .init(flag: "🇨🇳", country: "中国", name: "海南航空"),
        "CQH": .init(flag: "🇨🇳", country: "中国", name: "春秋航空"),
        "DKH": .init(flag: "🇨🇳", country: "中国", name: "吉祥航空"),
        "CXA": .init(flag: "🇨🇳", country: "中国", name: "廈門航空"),
        "CSZ": .init(flag: "🇨🇳", country: "中国", name: "深圳航空"),
        "CDG": .init(flag: "🇨🇳", country: "中国", name: "山東航空"),
        "CSC": .init(flag: "🇨🇳", country: "中国", name: "四川航空"),
        "CKK": .init(flag: "🇨🇳", country: "中国", name: "中国貨運航空"),
        "CAO": .init(flag: "🇨🇳", country: "中国", name: "中国国際貨運航空"),
        "CBJ": .init(flag: "🇨🇳", country: "中国", name: "北京首都航空"),
        "CDC": .init(flag: "🇨🇳", country: "中国", name: "長竜航空"),
        "CRZ": .init(flag: "🇨🇳", country: "中国", name: "中国郵政航空"),
        // Southeast Asia
        "SIA": .init(flag: "🇸🇬", country: "シンガポール", name: "シンガポール航空"),
        "TGW": .init(flag: "🇸🇬", country: "シンガポール", name: "スクート"),
        "THA": .init(flag: "🇹🇭", country: "タイ", name: "タイ国際航空"),
        "AIQ": .init(flag: "🇹🇭", country: "タイ", name: "タイ・エアアジア"),
        "TAX": .init(flag: "🇹🇭", country: "タイ", name: "タイ・エアアジアX"),
        "TVJ": .init(flag: "🇹🇭", country: "タイ", name: "タイ・ベトジェット"),
        "HVN": .init(flag: "🇻🇳", country: "ベトナム", name: "ベトナム航空"),
        "VJC": .init(flag: "🇻🇳", country: "ベトナム", name: "ベトジェットエア"),
        "BAV": .init(flag: "🇻🇳", country: "ベトナム", name: "バンブーエアウェイズ"),
        "PAL": .init(flag: "🇵🇭", country: "フィリピン", name: "フィリピン航空"),
        "CEB": .init(flag: "🇵🇭", country: "フィリピン", name: "セブパシフィック"),
        "APG": .init(flag: "🇵🇭", country: "フィリピン", name: "エアアジア・フィリピン"),
        "MAS": .init(flag: "🇲🇾", country: "マレーシア", name: "マレーシア航空"),
        "AXM": .init(flag: "🇲🇾", country: "マレーシア", name: "エアアジア"),
        "XAX": .init(flag: "🇲🇾", country: "マレーシア", name: "エアアジアX"),
        "MXD": .init(flag: "🇲🇾", country: "マレーシア", name: "バティック・エア・マレーシア"),
        "GIA": .init(flag: "🇮🇩", country: "インドネシア", name: "ガルーダ・インドネシア"),
        "RBA": .init(flag: "🇧🇳", country: "ブルネイ", name: "ロイヤルブルネイ航空"),
        // South Asia / Oceania
        "AIC": .init(flag: "🇮🇳", country: "インド", name: "エア・インディア"),
        "IGO": .init(flag: "🇮🇳", country: "インド", name: "インディゴ"),
        "ALK": .init(flag: "🇱🇰", country: "スリランカ", name: "スリランカ航空"),
        "QFA": .init(flag: "🇦🇺", country: "オーストラリア", name: "カンタス航空"),
        "JST": .init(flag: "🇦🇺", country: "オーストラリア", name: "ジェットスター"),
        "VOZ": .init(flag: "🇦🇺", country: "オーストラリア", name: "ヴァージン・オーストラリア"),
        "ANZ": .init(flag: "🇳🇿", country: "ニュージーランド", name: "ニュージーランド航空"),
        "FJI": .init(flag: "🇫🇯", country: "フィジー", name: "フィジー・エアウェイズ"),
        // North America
        "UAL": .init(flag: "🇺🇸", country: "アメリカ", name: "ユナイテッド航空"),
        "DAL": .init(flag: "🇺🇸", country: "アメリカ", name: "デルタ航空"),
        "AAL": .init(flag: "🇺🇸", country: "アメリカ", name: "アメリカン航空"),
        "HAL": .init(flag: "🇺🇸", country: "アメリカ", name: "ハワイアン航空"),
        "ASA": .init(flag: "🇺🇸", country: "アメリカ", name: "アラスカ航空"),
        "FDX": .init(flag: "🇺🇸", country: "アメリカ", name: "フェデックス"),
        "UPS": .init(flag: "🇺🇸", country: "アメリカ", name: "UPS"),
        "GTI": .init(flag: "🇺🇸", country: "アメリカ", name: "アトラス航空"),
        "PAC": .init(flag: "🇺🇸", country: "アメリカ", name: "ポーラーエアカーゴ"),
        "CKS": .init(flag: "🇺🇸", country: "アメリカ", name: "カリッタエア"),
        "NAC": .init(flag: "🇺🇸", country: "アメリカ", name: "ノーザンエアカーゴ"),
        "ACA": .init(flag: "🇨🇦", country: "カナダ", name: "エア・カナダ"),
        "WJA": .init(flag: "🇨🇦", country: "カナダ", name: "ウエストジェット"),
        "AMX": .init(flag: "🇲🇽", country: "メキシコ", name: "アエロメヒコ航空"),
        // Middle East / Africa
        "UAE": .init(flag: "🇦🇪", country: "UAE", name: "エミレーツ航空"),
        "ETD": .init(flag: "🇦🇪", country: "UAE", name: "エティハド航空"),
        "QTR": .init(flag: "🇶🇦", country: "カタール", name: "カタール航空"),
        "THY": .init(flag: "🇹🇷", country: "トルコ", name: "ターキッシュエアラインズ"),
        "ETH": .init(flag: "🇪🇹", country: "エチオピア", name: "エチオピア航空"),
        "SVA": .init(flag: "🇸🇦", country: "サウジアラビア", name: "サウディア"),
        // Europe
        "BAW": .init(flag: "🇬🇧", country: "イギリス", name: "ブリティッシュ・エアウェイズ"),
        "AFR": .init(flag: "🇫🇷", country: "フランス", name: "エールフランス"),
        "DLH": .init(flag: "🇩🇪", country: "ドイツ", name: "ルフトハンザ"),
        "GEC": .init(flag: "🇩🇪", country: "ドイツ", name: "ルフトハンザ・カーゴ"),
        "KLM": .init(flag: "🇳🇱", country: "オランダ", name: "KLMオランダ航空"),
        "FIN": .init(flag: "🇫🇮", country: "フィンランド", name: "フィンエアー"),
        "SWR": .init(flag: "🇨🇭", country: "スイス", name: "スイス国際航空"),
        "AUA": .init(flag: "🇦🇹", country: "オーストリア", name: "オーストリア航空"),
        "SAS": .init(flag: "🇸🇪", country: "北欧", name: "スカンジナビア航空"),
        "LOT": .init(flag: "🇵🇱", country: "ポーランド", name: "LOTポーランド航空"),
        "ITY": .init(flag: "🇮🇹", country: "イタリア", name: "ITAエアウェイズ"),
        "IBE": .init(flag: "🇪🇸", country: "スペイン", name: "イベリア航空"),
        "CLX": .init(flag: "🇱🇺", country: "ルクセンブルク", name: "カーゴルックス"),
        "MGL": .init(flag: "🇲🇳", country: "モンゴル", name: "MIATモンゴル航空"),
        "AFL": .init(flag: "🇷🇺", country: "ロシア", name: "アエロフロート"),
    ]

    // MARK: - IATA 2-Character Airline Codes (ACARS flight numbers)

    private static let iataAirlines: [String: AirlineInfo] = [
        // Japan
        "NH": .init(flag: "🇯🇵", country: "日本", name: "全日空"),
        "JL": .init(flag: "🇯🇵", country: "日本", name: "日本航空"),
        "MM": .init(flag: "🇯🇵", country: "日本", name: "ピーチ"),
        "GK": .init(flag: "🇯🇵", country: "日本", name: "ジェットスター・ジャパン"),
        "BC": .init(flag: "🇯🇵", country: "日本", name: "スカイマーク"),
        "7G": .init(flag: "🇯🇵", country: "日本", name: "スターフライヤー"),
        "HD": .init(flag: "🇯🇵", country: "日本", name: "AIRDO"),
        "6J": .init(flag: "🇯🇵", country: "日本", name: "ソラシドエア"),
        "IJ": .init(flag: "🇯🇵", country: "日本", name: "スプリング・ジャパン"),
        "ZG": .init(flag: "🇯🇵", country: "日本", name: "ZIPAIR"),
        "NQ": .init(flag: "🇯🇵", country: "日本", name: "エアージャパン"),
        "NU": .init(flag: "🇯🇵", country: "日本", name: "日本トランスオーシャン"),
        "JC": .init(flag: "🇯🇵", country: "日本", name: "日本エアコミューター"),
        "FW": .init(flag: "🇯🇵", country: "日本", name: "IBEXエアラインズ"),
        "JH": .init(flag: "🇯🇵", country: "日本", name: "フジドリームエアラインズ"),
        "OC": .init(flag: "🇯🇵", country: "日本", name: "オリエンタルエアブリッジ"),
        "MZ": .init(flag: "🇯🇵", country: "日本", name: "天草エアライン"),
        "KZ": .init(flag: "🇯🇵", country: "日本", name: "日本貨物航空"),
        // South Korea
        "KE": .init(flag: "🇰🇷", country: "韓国", name: "大韓航空"),
        "OZ": .init(flag: "🇰🇷", country: "韓国", name: "アシアナ航空"),
        "7C": .init(flag: "🇰🇷", country: "韓国", name: "チェジュ航空"),
        "LJ": .init(flag: "🇰🇷", country: "韓国", name: "ジンエアー"),
        "TW": .init(flag: "🇰🇷", country: "韓国", name: "ティーウェイ航空"),
        "BX": .init(flag: "🇰🇷", country: "韓国", name: "エアプサン"),
        "ZE": .init(flag: "🇰🇷", country: "韓国", name: "イースター航空"),
        "RS": .init(flag: "🇰🇷", country: "韓国", name: "エアソウル"),
        "YP": .init(flag: "🇰🇷", country: "韓国", name: "エアプレミア"),
        "KJ": .init(flag: "🇰🇷", country: "韓国", name: "エアインチョン"),
        // Hong Kong & Macau
        "CX": .init(flag: "🇭🇰", country: "香港", name: "キャセイパシフィック"),
        "HX": .init(flag: "🇭🇰", country: "香港", name: "香港航空"),
        "UO": .init(flag: "🇭🇰", country: "香港", name: "香港エクスプレス"),
        "LD": .init(flag: "🇭🇰", country: "香港", name: "エアホンコン"),
        "NX": .init(flag: "🇲🇴", country: "マカオ", name: "マカオ航空"),
        // Taiwan
        "CI": .init(flag: "🇹🇼", country: "台湾", name: "チャイナエアライン"),
        "BR": .init(flag: "🇹🇼", country: "台湾", name: "エバー航空"),
        "JX": .init(flag: "🇹🇼", country: "台湾", name: "スターラックス航空"),
        "IT": .init(flag: "🇹🇼", country: "台湾", name: "タイガーエア台湾"),
        "AE": .init(flag: "🇹🇼", country: "台湾", name: "マンダリン航空"),
        "B7": .init(flag: "🇹🇼", country: "台湾", name: "ユニー航空"),
        // China
        "CA": .init(flag: "🇨🇳", country: "中国", name: "中国国際航空"),
        "MU": .init(flag: "🇨🇳", country: "中国", name: "中国東方航空"),
        "CZ": .init(flag: "🇨🇳", country: "中国", name: "中国南方航空"),
        "HU": .init(flag: "🇨🇳", country: "中国", name: "海南航空"),
        "9C": .init(flag: "🇨🇳", country: "中国", name: "春秋航空"),
        "HO": .init(flag: "🇨🇳", country: "中国", name: "吉祥航空"),
        "MF": .init(flag: "🇨🇳", country: "中国", name: "廈門航空"),
        "ZH": .init(flag: "🇨🇳", country: "中国", name: "深圳航空"),
        "SC": .init(flag: "🇨🇳", country: "中国", name: "山東航空"),
        "3U": .init(flag: "🇨🇳", country: "中国", name: "四川航空"),
        "CK": .init(flag: "🇨🇳", country: "中国", name: "中国貨運航空"),
        "JD": .init(flag: "🇨🇳", country: "中国", name: "北京首都航空"),
        "GJ": .init(flag: "🇨🇳", country: "中国", name: "長竜航空"),
        "CF": .init(flag: "🇨🇳", country: "中国", name: "中国郵政航空"),
        // Southeast Asia
        "SQ": .init(flag: "🇸🇬", country: "シンガポール", name: "シンガポール航空"),
        "TR": .init(flag: "🇸🇬", country: "シンガポール", name: "スクート"),
        "TG": .init(flag: "🇹🇭", country: "タイ", name: "タイ国際航空"),
        "FD": .init(flag: "🇹🇭", country: "タイ", name: "タイ・エアアジア"),
        "XJ": .init(flag: "🇹🇭", country: "タイ", name: "タイ・エアアジアX"),
        "VZ": .init(flag: "🇹🇭", country: "タイ", name: "タイ・ベトジェット"),
        "VN": .init(flag: "🇻🇳", country: "ベトナム", name: "ベトナム航空"),
        "VJ": .init(flag: "🇻🇳", country: "ベトナム", name: "ベトジェットエア"),
        "QH": .init(flag: "🇻🇳", country: "ベトナム", name: "バンブーエアウェイズ"),
        "PR": .init(flag: "🇵🇭", country: "フィリピン", name: "フィリピン航空"),
        "5J": .init(flag: "🇵🇭", country: "フィリピン", name: "セブパシフィック"),
        "Z2": .init(flag: "🇵🇭", country: "フィリピン", name: "エアアジア・フィリピン"),
        "MH": .init(flag: "🇲🇾", country: "マレーシア", name: "マレーシア航空"),
        "AK": .init(flag: "🇲🇾", country: "マレーシア", name: "エアアジア"),
        "D7": .init(flag: "🇲🇾", country: "マレーシア", name: "エアアジアX"),
        "OD": .init(flag: "🇲🇾", country: "マレーシア", name: "バティック・エア・マレーシア"),
        "GA": .init(flag: "🇮🇩", country: "インドネシア", name: "ガルーダ・インドネシア"),
        "BI": .init(flag: "🇧🇳", country: "ブルネイ", name: "ロイヤルブルネイ航空"),
        // South Asia / Oceania
        "AI": .init(flag: "🇮🇳", country: "インド", name: "エア・インディア"),
        "6E": .init(flag: "🇮🇳", country: "インド", name: "インディゴ"),
        "UL": .init(flag: "🇱🇰", country: "スリランカ", name: "スリランカ航空"),
        "QF": .init(flag: "🇦🇺", country: "オーストラリア", name: "カンタス航空"),
        "JQ": .init(flag: "🇦🇺", country: "オーストラリア", name: "ジェットスター"),
        "VA": .init(flag: "🇦🇺", country: "オーストラリア", name: "ヴァージン・オーストラリア"),
        "NZ": .init(flag: "🇳🇿", country: "ニュージーランド", name: "ニュージーランド航空"),
        "FJ": .init(flag: "🇫🇯", country: "フィジー", name: "フィジー・エアウェイズ"),
        // North America
        "UA": .init(flag: "🇺🇸", country: "アメリカ", name: "ユナイテッド航空"),
        "DL": .init(flag: "🇺🇸", country: "アメリカ", name: "デルタ航空"),
        "AA": .init(flag: "🇺🇸", country: "アメリカ", name: "アメリカン航空"),
        "HA": .init(flag: "🇺🇸", country: "アメリカ", name: "ハワイアン航空"),
        "AS": .init(flag: "🇺🇸", country: "アメリカ", name: "アラスカ航空"),
        "FX": .init(flag: "🇺🇸", country: "アメリカ", name: "フェデックス"),
        "5X": .init(flag: "🇺🇸", country: "アメリカ", name: "UPS"),
        "5Y": .init(flag: "🇺🇸", country: "アメリカ", name: "アトラス航空"),
        "PO": .init(flag: "🇺🇸", country: "アメリカ", name: "ポーラーエアカーゴ"),
        "K4": .init(flag: "🇺🇸", country: "アメリカ", name: "カリッタエア"),
        "AC": .init(flag: "🇨🇦", country: "カナダ", name: "エア・カナダ"),
        "WS": .init(flag: "🇨🇦", country: "カナダ", name: "ウエストジェット"),
        "AM": .init(flag: "🇲🇽", country: "メキシコ", name: "アエロメヒコ航空"),
        // Middle East / Africa
        "EK": .init(flag: "🇦🇪", country: "UAE", name: "エミレーツ航空"),
        "EY": .init(flag: "🇦🇪", country: "UAE", name: "エティハド航空"),
        "QR": .init(flag: "🇶🇦", country: "カタール", name: "カタール航空"),
        "TK": .init(flag: "🇹🇷", country: "トルコ", name: "ターキッシュエアラインズ"),
        "ET": .init(flag: "🇪🇹", country: "エチオピア", name: "エチオピア航空"),
        "SV": .init(flag: "🇸🇦", country: "サウジアラビア", name: "サウディア"),
        // Europe
        "BA": .init(flag: "🇬🇧", country: "イギリス", name: "ブリティッシュ・エアウェイズ"),
        "AF": .init(flag: "🇫🇷", country: "フランス", name: "エールフランス"),
        "LH": .init(flag: "🇩🇪", country: "ドイツ", name: "ルフトハンザ"),
        "KL": .init(flag: "🇳🇱", country: "オランダ", name: "KLMオランダ航空"),
        "AY": .init(flag: "🇫🇮", country: "フィンランド", name: "フィンエアー"),
        "LX": .init(flag: "🇨🇭", country: "スイス", name: "スイス国際航空"),
        "OS": .init(flag: "🇦🇹", country: "オーストリア", name: "オーストリア航空"),
        "SK": .init(flag: "🇸🇪", country: "北欧", name: "スカンジナビア航空"),
        "LO": .init(flag: "🇵🇱", country: "ポーランド", name: "LOTポーランド航空"),
        "AZ": .init(flag: "🇮🇹", country: "イタリア", name: "ITAエアウェイズ"),
        "IB": .init(flag: "🇪🇸", country: "スペイン", name: "イベリア航空"),
        "CV": .init(flag: "🇱🇺", country: "ルクセンブルク", name: "カーゴルックス"),
        "OM": .init(flag: "🇲🇳", country: "モンゴル", name: "MIATモンゴル航空"),
        "SU": .init(flag: "🇷🇺", country: "ロシア", name: "アエロフロート"),
    ]

    private static func isAsciiLetter(_ ch: Character) -> Bool {
        guard let scalar = ch.asciiValue else { return false }
        return scalar >= 65 && scalar <= 90
    }

    private static func isAsciiDigit(_ ch: Character) -> Bool {
        guard let scalar = ch.asciiValue else { return false }
        return scalar >= 48 && scalar <= 57
    }

    private static func lookupAirlineIcao(_ code: String) -> AirlineInfo? {
        let chars = Array(code)
        guard chars.count >= 3 else { return nil }
        // Require leading 3 uppercase ASCII letters followed by digit or end (avoids N-numbers)
        guard isAsciiLetter(chars[0]), isAsciiLetter(chars[1]), isAsciiLetter(chars[2]) else {
            return nil
        }
        if chars.count > 3 && !isAsciiDigit(chars[3]) {
            return nil
        }
        let prefix = String(chars[0..<3])
        return icaoAirlines[prefix]
    }

    private static func lookupAirlineIata(_ code: String) -> AirlineInfo? {
        let chars = Array(code)
        guard chars.count >= 3 else { return nil }
        // Require 2-char code followed by a digit (e.g. JL0001, 7G012, 6J045)
        guard isAsciiDigit(chars[2]) else { return nil }
        let prefix = String(chars[0..<2])
        return iataAirlines[prefix]
    }

    // MARK: - Aircraft Registration Prefixes

    private static func lookupRegistration(_ raw: String) -> CountryInfo? {
        let reg = raw.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n")).uppercased()
        guard !reg.isEmpty, reg != "UNKNOWN", reg != "GROUND" else { return nil }

        // Most specific prefixes first (especially B-* splits: HK / Macau / Taiwan vs China)
        let compact = reg.replacingOccurrences(of: "-", with: "")

        if reg.hasPrefix("JA") { return CountryInfo(flag: "🇯🇵", name: "日本") }
        if reg.hasPrefix("HL") { return CountryInfo(flag: "🇰🇷", name: "韓国") }

        // Hong Kong: B-Hxx / B-Kxx / B-Lxx
        if compact.hasPrefix("BH") || compact.hasPrefix("BK") || compact.hasPrefix("BL") {
            return CountryInfo(flag: "🇭🇰", name: "香港")
        }
        // Macau: B-Mxx
        if compact.hasPrefix("BM") {
            return CountryInfo(flag: "🇲🇴", name: "マカオ")
        }
        // Taiwan: B-16xxx / B-17xxx / B-18xxx / B-50xxx / B-58xxx
        for tw in ["B16", "B17", "B18", "B50", "B58"] {
            if compact.hasPrefix(tw) {
                return CountryInfo(flag: "🇹🇼", name: "台湾")
            }
        }
        // Mainland China: B-xxxx / B1..B9
        if reg.hasPrefix("B-") || (compact.count >= 4 && compact.first == "B" && compact.dropFirst().first.map(isAsciiDigit) == true) {
            return CountryInfo(flag: "🇨🇳", name: "中国")
        }

        // USA: N followed by 1..9
        let chars = Array(reg)
        if chars.count >= 2 && chars[0] == "N" && chars[1] >= "1" && chars[1] <= "9" {
            return CountryInfo(flag: "🇺🇸", name: "アメリカ")
        }

        // Canada
        if reg.hasPrefix("C-") || reg.hasPrefix("CF") || reg.hasPrefix("CG") {
            return CountryInfo(flag: "🇨🇦", name: "カナダ")
        }

        // UK: G-xxxx or exact 5-char G + 4 ASCII letters (never matches "GROUND")
        if reg.hasPrefix("G-") || (chars.count == 5 && chars[0] == "G" && chars.dropFirst().allSatisfy(isAsciiLetter)) {
            return CountryInfo(flag: "🇬🇧", name: "イギリス")
        }
        if reg.hasPrefix("F-") { return CountryInfo(flag: "🇫🇷", name: "フランス") }
        if reg.hasPrefix("D-") { return CountryInfo(flag: "🇩🇪", name: "ドイツ") }
        if reg.hasPrefix("I-") { return CountryInfo(flag: "🇮🇹", name: "イタリア") }

        let twoCharTable: [(String, String, String)] = [
            ("VH", "🇦🇺", "オーストラリア"),
            ("ZK", "🇳🇿", "ニュージーランド"),
            ("9V", "🇸🇬", "シンガポール"),
            ("HS", "🇹🇭", "タイ"),
            ("VN", "🇻🇳", "ベトナム"),
            ("RP", "🇵🇭", "フィリピン"),
            ("9M", "🇲🇾", "マレーシア"),
            ("PK", "🇮🇩", "インドネシア"),
            ("VT", "🇮🇳", "インド"),
            ("A6", "🇦🇪", "UAE"),
            ("A7", "🇶🇦", "カタール"),
            ("TC", "🇹🇷", "トルコ"),
            ("PH", "🇳🇱", "オランダ"),
            ("OH", "🇫🇮", "フィンランド"),
            ("HB", "🇨🇭", "スイス"),
            ("OE", "🇦🇹", "オーストリア"),
            ("EI", "🇮🇪", "アイルランド"),
            ("EC", "🇪🇸", "スペイン"),
            ("SP", "🇵🇱", "ポーランド"),
            ("SE", "🇸🇪", "スウェーデン"),
            ("LN", "🇳🇴", "ノルウェー"),
            ("OY", "🇩🇰", "デンマーク"),
            ("LX", "🇱🇺", "ルクセンブルク"),
            ("OO", "🇧🇪", "ベルギー"),
            ("CS", "🇵🇹", "ポルトガル"),
            ("JU", "🇲🇳", "モンゴル"),
            ("V8", "🇧🇳", "ブルネイ"),
            ("XA", "🇲🇽", "メキシコ"),
            ("XB", "🇲🇽", "メキシコ"),
            ("XC", "🇲🇽", "メキシコ"),
            ("ET", "🇪🇹", "エチオピア"),
            ("HZ", "🇸🇦", "サウジアラビア"),
            ("RA", "🇷🇺", "ロシア"),
            ("RF", "🇷🇺", "ロシア"),
            ("4R", "🇱🇰", "スリランカ"),
            ("S2", "🇧🇩", "バングラデシュ"),
            ("AP", "🇵🇰", "パキスタン"),
            ("P2", "🇵🇬", "パプアニューギニア"),
            ("DQ", "🇫🇯", "フィジー"),
        ]
        for (prefix, flag, name) in twoCharTable where compact.hasPrefix(prefix) {
            return CountryInfo(flag: flag, name: name)
        }
        return nil
    }
}
