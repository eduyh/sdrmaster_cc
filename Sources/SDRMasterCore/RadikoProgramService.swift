import Foundation

public enum RadikoProgramError: LocalizedError, Sendable {
    case invalidURL
    case httpError(Int)
    case areaDetectionFailed
    case xmlParseFailed

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "番組表XMLのURLが不正です"
        case .httpError(let code):
            return "radiko サーバーエラー (HTTP \(code))"
        case .areaDetectionFailed:
            return "エリア判定 (IP) に失敗しました。手動で都道府県を選択してください"
        case .xmlParseFailed:
            return "番組表XMLの解析に失敗しました"
        }
    }
}

/// Fetches and parses public radiko v3 XML program schedules (opt-in only).
public final class RadikoProgramService: Sendable {
    private struct KnownFrequency {
        let freqHz: UInt32
        let band: RadioBand
        let stationId: String
    }

    private static let knownFrequencies: [KnownFrequency] = [
        // Kansai FM / Wide-FM
        KnownFrequency(freqHz: 76_500_000, band: .fm, stationId: "CCL"),
        KnownFrequency(freqHz: 80_200_000, band: .fm, stationId: "802"),
        KnownFrequency(freqHz: 85_100_000, band: .fm, stationId: "FMO"),
        KnownFrequency(freqHz: 88_100_000, band: .fm, stationId: "JOAK-FM"),
        KnownFrequency(freqHz: 89_400_000, band: .fm, stationId: "ALPHA-STATION"),
        KnownFrequency(freqHz: 89_900_000, band: .fm, stationId: "KISSFMKOBE"),
        KnownFrequency(freqHz: 90_600_000, band: .fm, stationId: "MBS"),
        KnownFrequency(freqHz: 91_900_000, band: .fm, stationId: "OBC"),
        KnownFrequency(freqHz: 93_300_000, band: .fm, stationId: "ABC"),
        // Kanto FM / Wide-FM
        KnownFrequency(freqHz: 78_000_000, band: .fm, stationId: "BAYFM78"),
        KnownFrequency(freqHz: 79_500_000, band: .fm, stationId: "NACK5"),
        KnownFrequency(freqHz: 80_000_000, band: .fm, stationId: "FMT"),
        KnownFrequency(freqHz: 81_300_000, band: .fm, stationId: "FMJ"),
        KnownFrequency(freqHz: 82_500_000, band: .fm, stationId: "JOAK-FM"),
        KnownFrequency(freqHz: 84_700_000, band: .fm, stationId: "YFM"),
        KnownFrequency(freqHz: 89_700_000, band: .fm, stationId: "INT"),
        KnownFrequency(freqHz: 90_500_000, band: .fm, stationId: "TBS"),
        KnownFrequency(freqHz: 91_600_000, band: .fm, stationId: "QRR"),
        KnownFrequency(freqHz: 93_000_000, band: .fm, stationId: "LFR"),
        // AM (Medium Wave)
        KnownFrequency(freqHz: 558_000, band: .am, stationId: "CRK"),
        KnownFrequency(freqHz: 594_000, band: .am, stationId: "JOAK"),
        KnownFrequency(freqHz: 666_000, band: .am, stationId: "JOBK"),
        KnownFrequency(freqHz: 954_000, band: .am, stationId: "TBS"),
        KnownFrequency(freqHz: 1_008_000, band: .am, stationId: "ABC"),
        KnownFrequency(freqHz: 1_134_000, band: .am, stationId: "QRR"),
        KnownFrequency(freqHz: 1_143_000, band: .am, stationId: "KBS"),
        KnownFrequency(freqHz: 1_179_000, band: .am, stationId: "MBS"),
        KnownFrequency(freqHz: 1_242_000, band: .am, stationId: "LFR"),
        KnownFrequency(freqHz: 1_314_000, band: .am, stationId: "OBC"),
        // Shortwave (SW)
        KnownFrequency(freqHz: 3_925_000, band: .sw, stationId: "RN1"),
        KnownFrequency(freqHz: 3_945_000, band: .sw, stationId: "RN2"),
        KnownFrequency(freqHz: 6_055_000, band: .sw, stationId: "RN1"),
        KnownFrequency(freqHz: 6_115_000, band: .sw, stationId: "RN2"),
        KnownFrequency(freqHz: 9_595_000, band: .sw, stationId: "RN1"),
    ]

    public static func detectAreaId() async throws -> String {
        guard let url = URL(string: "https://radiko.jp/area") else {
            throw RadikoProgramError.invalidURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("SDR-Master/2.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RadikoProgramError.httpError(http.statusCode)
        }
        guard let body = String(data: data, encoding: .utf8),
              let range = body.range(of: #"JP\d{1,2}"#, options: .regularExpression) else {
            throw RadikoProgramError.areaDetectionFailed
        }
        return String(body[range])
    }

    public static func fetchTodayPrograms(areaId: String) async throws -> (resolvedAreaId: String, guides: [String: RadioStationGuide]) {
        let resolved: String
        if areaId == "auto" || areaId.isEmpty {
            resolved = try await detectAreaId()
        } else {
            resolved = areaId
        }
        guard let url = URL(string: "https://radiko.jp/v3/program/today/\(resolved).xml") else {
            throw RadikoProgramError.invalidURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("SDR-Master/2.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RadikoProgramError.httpError(http.statusCode)
        }
        let guides = try parseProgramXml(data)
        return (resolved, guides)
    }

    public static func parseProgramXml(_ data: Data) throws -> [String: RadioStationGuide] {
        let delegate = RadikoXmlParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw RadikoProgramError.xmlParseFailed
        }
        return delegate.result
    }

    public static func resolveStationId(
        freqHz: UInt32,
        band: RadioBand,
        stationName: String,
        presets: [RadioStationPreset],
        guides: [String: RadioStationGuide]
    ) -> String? {
        guard !guides.isEmpty else { return nil }
        let tol: UInt32 = (band == .fm) ? 50_000 : 3_000

        // 1. Match presets with explicit radikoStationId
        for preset in presets where preset.band == band {
            let diff = preset.freqHz > freqHz ? (preset.freqHz - freqHz) : (freqHz - preset.freqHz)
            if diff <= tol, let sid = preset.radikoStationId, guides[sid] != nil {
                return sid
            }
        }

        // 2. Match known frequency table
        for entry in knownFrequencies where entry.band == band {
            let diff = entry.freqHz > freqHz ? (entry.freqHz - freqHz) : (freqHz - entry.freqHz)
            if diff <= tol && guides[entry.stationId] != nil {
                return entry.stationId
            }
        }

        // 3. Fallback substring match on stationName
        let normName = normalizeStationName(stationName)
        if !normName.isEmpty {
            // Exact or ID match first
            for (sid, guide) in guides {
                if normalizeStationName(sid) == normName || normalizeStationName(guide.stationName) == normName {
                    return sid
                }
            }
            for (sid, guide) in guides {
                let normGuide = normalizeStationName(guide.stationName)
                if (!normGuide.isEmpty && (normName.contains(normGuide) || normGuide.contains(normName))) {
                    return sid
                }
            }
        }

        return nil
    }

    private static func normalizeStationName(_ raw: String) -> String {
        var s = raw.lowercased()
        for token in ["(ワイドfm)", "（ワイドfm）", "ワイドfm", "ラジオ", " ", "　", "-", "_", "(大阪)", "(東京)", "（大阪）", "（東京）"] {
            s = s.replacingOccurrences(of: token, with: "")
        }
        return s
    }

    fileprivate static func cleanHtmlText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var s = raw
        s = s.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\r\n", with: "\n")
        s = s.replacingOccurrences(of: "\r", with: "\n")
        s = s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class RadikoXmlParserDelegate: NSObject, XMLParserDelegate {
    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "Asia/Tokyo")
        df.dateFormat = "yyyyMMddHHmmss"
        return df
    }()

    var result: [String: RadioStationGuide] = [:]

    private var currentStationId: String = ""
    private var currentStationName: String = ""
    private var currentPrograms: [RadioProgramItem] = []

    private var inStation = false
    private var inProg = false
    private var inMetas = false

    private var progId = ""
    private var progFt = ""
    private var progTo = ""
    private var progTitle = ""
    private var progPerformer = ""
    private var progDesc = ""
    private var progInfo = ""
    private var progUrl = ""

    private var currentText = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentText = ""
        switch elementName {
        case "station":
            inStation = true
            currentStationId = attributeDict["id"] ?? ""
            currentStationName = ""
            currentPrograms = []
        case "metas":
            inMetas = true
        case "prog":
            inProg = true
            progId = attributeDict["id"] ?? ""
            progFt = attributeDict["ft"] ?? ""
            progTo = attributeDict["to"] ?? ""
            progTitle = ""
            progPerformer = ""
            progDesc = ""
            progInfo = ""
            progUrl = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "name":
            if inStation && !inProg && !inMetas && !trimmed.isEmpty {
                currentStationName = trimmed
            }
        case "title":
            if inProg && !inMetas { progTitle = trimmed }
        case "pfm":
            if inProg && !inMetas { progPerformer = trimmed }
        case "desc":
            if inProg && !inMetas { progDesc = RadikoProgramService.cleanHtmlText(currentText) }
        case "info":
            if inProg && !inMetas { progInfo = RadikoProgramService.cleanHtmlText(currentText) }
        case "url":
            if inProg && !inMetas { progUrl = trimmed }
        case "metas":
            inMetas = false
        case "prog":
            if inProg,
               let start = Self.dateFormatter.date(from: progFt),
               let end = Self.dateFormatter.date(from: progTo) {
                let combinedDesc: String
                if progDesc.isEmpty {
                    combinedDesc = progInfo
                } else if progInfo.isEmpty || progInfo == progDesc {
                    combinedDesc = progDesc
                } else if progInfo.contains(progDesc) {
                    combinedDesc = progInfo
                } else {
                    combinedDesc = "\(progDesc)\n\n\(progInfo)"
                }
                let itemId = progId.isEmpty ? "\(currentStationId)-\(progFt)" : "\(currentStationId)-\(progId)"
                let item = RadioProgramItem(
                    id: itemId,
                    stationId: currentStationId,
                    stationName: currentStationName,
                    title: progTitle,
                    performer: progPerformer,
                    description: combinedDesc,
                    startTime: start,
                    endTime: end,
                    urlString: progUrl
                )
                currentPrograms.append(item)
            }
            inProg = false
        case "station":
            if inStation && !currentStationId.isEmpty {
                let sorted = currentPrograms.sorted { $0.startTime < $1.startTime }
                result[currentStationId] = RadioStationGuide(
                    stationId: currentStationId,
                    stationName: currentStationName.isEmpty ? currentStationId : currentStationName,
                    programs: sorted
                )
            }
            inStation = false
            currentStationId = ""
            currentStationName = ""
            currentPrograms = []
        default:
            break
        }
        currentText = ""
    }
}
