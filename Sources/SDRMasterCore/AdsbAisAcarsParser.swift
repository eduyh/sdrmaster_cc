import Foundation

// MARK: - Mode-S / ADS-B Parser

public enum AdsbParser {
    private static let callsignCharset = Array("#ABCDEFGHIJKLMNOPQRSTUVWXYZ##### ###############0123456789######")

    /// Updates aircraft dictionary with a verified 112-bit (14-byte) Mode-S DF17/DF18 frame.
    /// Returns updated ICAO hex if parsed, nil otherwise.
    @discardableResult
    public static func parseFrame(
        _ bytes: [UInt8],
        signalDbfs: Float,
        timestamp: Date = Date(),
        into table: inout [String: AdsbAircraft]
    ) -> String? {
        guard bytes.count >= 14 else { return nil }
        let df = (bytes[0] >> 3) & 0x1F
        guard df == 17 || df == 18 else { return nil }

        let icao = String(format: "%02X%02X%02X", bytes[1], bytes[2], bytes[3])
        var ac = table[icao] ?? AdsbAircraft(icaoHex: icao)
        ac.messageCount += 1
        ac.signalDbfs = signalDbfs
        ac.lastSeen = timestamp

        let me = Array(bytes[4..<11]) // 7-byte ME payload
        let tc = (me[0] >> 3) & 0x1F

        switch tc {
        case 1...4:
            // Aircraft Identification (Callsign)
            let bits = (UInt64(me[1]) << 40) | (UInt64(me[2]) << 32) | (UInt64(me[3]) << 24) |
                       (UInt64(me[4]) << 16) | (UInt64(me[5]) << 8) | UInt64(me[6])
            var chars = ""
            for i in 0..<8 {
                let shift = (7 - i) * 6
                let idx = Int((bits >> shift) & 0x3F)
                let ch = callsignCharset[idx]
                if ch != "#" { chars.append(ch) }
            }
            let cs = chars.trimmingCharacters(in: .whitespaces)
            if !cs.isEmpty { ac.callsign = cs }

        case 9...18, 20...22:
            // Airborne Position (Barometric / GNSS)
            let alt12 = (Int(me[1]) << 4) | Int((me[2] >> 4) & 0x0F)
            if alt12 != 0 {
                let qBit = (alt12 & 0x10) != 0
                if qBit {
                    let n = ((alt12 >> 5) << 4) | (alt12 & 0x0F)
                    ac.altitudeFt = n * 25 - 1000
                }
            }
            let isOdd = ((me[2] >> 2) & 1) != 0
            let latRaw = (Int(me[2] & 0x03) << 15) | (Int(me[3]) << 7) | Int((me[4] >> 1) & 0x7F)
            let lonRaw = (Int(me[4] & 0x01) << 16) | (Int(me[5]) << 8) | Int(me[6])
            let sample = AdsbCprSample(latRaw: latRaw, lonRaw: lonRaw, isOdd: isOdd, timestamp: timestamp)
            if isOdd {
                ac.oddCpr = sample
            } else {
                ac.evenCpr = sample
            }
            if let even = ac.evenCpr, let odd = ac.oddCpr,
               abs(even.timestamp.timeIntervalSince(odd.timestamp)) <= 12.0 {
                let mostRecentOdd = odd.timestamp >= even.timestamp
                if let pos = decodeCprGlobal(even: even, odd: odd, useOdd: mostRecentOdd) {
                    ac.latitude = pos.lat
                    ac.longitude = pos.lon
                }
            }

        case 19:
            // Airborne Velocity
            let subtype = me[0] & 0x07
            guard (1...4).contains(subtype) else { break }
            if subtype == 1 || subtype == 2 {
                let ewSign = (me[1] >> 2) & 1
                let ewRaw = ((Int(me[1] & 0x03) << 8) | Int(me[2])) - 1
                let nsSign = (me[3] >> 7) & 1
                let nsRaw = ((Int(me[3] & 0x7F) << 3) | Int((me[4] >> 5) & 0x07)) - 1
                if ewRaw >= 0 && nsRaw >= 0 {
                    let scale = (subtype == 2) ? 4.0 : 1.0
                    let vx = Double(ewSign == 1 ? -ewRaw : ewRaw) * scale
                    let vy = Double(nsSign == 1 ? -nsRaw : nsRaw) * scale
                    ac.speedKt = hypot(vx, vy)
                    if ewRaw > 0 || nsRaw > 0 {
                        var hdg = atan2(vx, vy) * 180.0 / .pi
                        if hdg < 0 { hdg += 360.0 }
                        ac.headingDeg = hdg
                    }
                }
            } else {
                // Subtype 3/4: Airspeed + magnetic heading
                let hdgAvail = (me[1] >> 2) & 1
                if hdgAvail == 1 {
                    let hdgRaw = (Int(me[1] & 0x03) << 8) | Int(me[2])
                    ac.headingDeg = Double(hdgRaw) * 360.0 / 1024.0
                }
                let asRaw = ((Int(me[3] & 0x7F) << 3) | Int((me[4] >> 5) & 0x07)) - 1
                if asRaw >= 0 {
                    let scale = (subtype == 4) ? 4.0 : 1.0
                    ac.speedKt = Double(asRaw) * scale
                }
            }
            let vrSign = (me[4] >> 3) & 1
            let vrRaw = ((Int(me[4] & 0x07) << 6) | Int((me[5] >> 2) & 0x3F)) - 1
            if vrRaw >= 0 {
                ac.verticalRateFpm = (vrSign == 1 ? -1 : 1) * vrRaw * 64
            }

        default:
            break
        }

        table[icao] = ac
        return icao
    }

    public static func decodeCprGlobal(even: AdsbCprSample, odd: AdsbCprSample, useOdd: Bool) -> (lat: Double, lon: Double)? {
        let dLat0 = 360.0 / 60.0
        let dLat1 = 360.0 / 59.0
        let latCprE = Double(even.latRaw) / 131072.0
        let latCprO = Double(odd.latRaw) / 131072.0
        let lonCprE = Double(even.lonRaw) / 131072.0
        let lonCprO = Double(odd.lonRaw) / 131072.0

        let j = floor(59.0 * latCprE - 60.0 * latCprO + 0.5)
        var rlat0 = dLat0 * (cprMod(j, 60.0) + latCprE)
        var rlat1 = dLat1 * (cprMod(j, 59.0) + latCprO)
        if rlat0 >= 270.0 { rlat0 -= 360.0 }
        if rlat1 >= 270.0 { rlat1 -= 360.0 }

        let nl0 = cprNL(rlat0)
        let nl1 = cprNL(rlat1)
        guard nl0 == nl1 else { return nil }

        let rlat = useOdd ? rlat1 : rlat0
        let nl = max(nl0 - (useOdd ? 1 : 0), 1)
        let dLon = 360.0 / Double(nl)
        let m = floor(lonCprE * Double(nl0 - 1) - lonCprO * Double(nl0) + 0.5)
        var rlon = dLon * (cprMod(m, Double(nl)) + (useOdd ? lonCprO : lonCprE))
        if rlon >= 180.0 { rlon -= 360.0 }

        guard (-90.0...90.0).contains(rlat) && (-180.0...180.0).contains(rlon) else { return nil }
        return (rlat, rlon)
    }

    private static func cprMod(_ a: Double, _ b: Double) -> Double {
        let r = a.truncatingRemainder(dividingBy: b)
        return r < 0 ? r + b : r
    }

    private static func cprNL(_ lat: Double) -> Int {
        let a = abs(lat)
        if a >= 87.0 { return 1 }
        if a == 0.0 { return 59 }
        let nz = 15.0
        let term = 1.0 - cos(.pi / (2.0 * nz))
        let denom = pow(cos(.pi * a / 180.0), 2.0)
        guard denom > 1e-9 else { return 1 }
        let inner = 1.0 - term / denom
        guard inner >= -1.0 && inner <= 1.0 else { return 1 }
        let val = floor((2.0 * .pi) / acos(inner))
        return max(1, min(59, Int(val)))
    }
}

// MARK: - AIS Binary Payload Parser (ITU-R M.1371)

public enum AisParser {
    private static func getUnsigned(_ bytes: [UInt8], start: Int, len: Int) -> UInt64 {
        guard start >= 0 && len > 0 && len <= 64 && (start + len) <= bytes.count * 8 else { return 0 }
        var val: UInt64 = 0
        for i in 0..<len {
            let bitPos = start + i
            let bit = (bytes[bitPos / 8] >> (7 - (bitPos % 8))) & 1
            val = (val << 1) | UInt64(bit)
        }
        return val
    }

    private static func getSigned(_ bytes: [UInt8], start: Int, len: Int) -> Int64 {
        let u = getUnsigned(bytes, start: start, len: len)
        let signBit: UInt64 = 1 << (len - 1)
        if (u & signBit) != 0 {
            let mask: UInt64 = (len == 64) ? ~0 : ~((UInt64(1) << len) - 1)
            return Int64(bitPattern: u | mask)
        }
        return Int64(u)
    }

    private static func getString(_ bytes: [UInt8], start: Int, charCount: Int) -> String {
        var out = ""
        for i in 0..<charCount {
            let c = Int(getUnsigned(bytes, start: start + i * 6, len: 6))
            if c == 0 || c == 64 { break } // '@' terminator
            let ascii = (c < 32) ? (c + 64) : c
            if let scalar = UnicodeScalar(ascii) {
                out.append(Character(scalar))
            }
        }
        return out.replacingOccurrences(of: "@", with: "").trimmingCharacters(in: .whitespaces)
    }

    @discardableResult
    public static func parsePayload(
        _ bytes: [UInt8],
        channel: String,
        timestamp: Date = Date(),
        into table: inout [UInt32: AisVessel]
    ) -> UInt32? {
        guard bytes.count >= 5 else { return nil }
        let msgType = Int(getUnsigned(bytes, start: 0, len: 6))
        let mmsi = UInt32(getUnsigned(bytes, start: 8, len: 30))
        guard mmsi > 0 else { return nil }

        var v = table[mmsi] ?? AisVessel(mmsi: mmsi)
        v.messageCount += 1
        v.channel = channel
        v.lastSeen = timestamp

        switch msgType {
        case 1, 2, 3:
            guard bytes.count * 8 >= 168 else { return nil }
            v.navStatus = Int(getUnsigned(bytes, start: 38, len: 4))
            let sog = Int(getUnsigned(bytes, start: 50, len: 10))
            if sog < 1023 { v.speedKt = Double(sog) * 0.1 }
            let lonRaw = getSigned(bytes, start: 61, len: 28)
            let latRaw = getSigned(bytes, start: 89, len: 27)
            let lon = Double(lonRaw) / 600_000.0
            let lat = Double(latRaw) / 600_000.0
            if (-180.0...180.0).contains(lon) && (-90.0...90.0).contains(lat) && lonRaw != 0x6791AC0 && latRaw != 0x3412140 {
                v.longitude = lon
                v.latitude = lat
            }
            let cog = Int(getUnsigned(bytes, start: 116, len: 12))
            if cog < 3600 { v.courseDeg = Double(cog) * 0.1 }
            let hdg = Int(getUnsigned(bytes, start: 128, len: 9))
            if hdg < 360 { v.headingDeg = hdg }

        case 5:
            guard bytes.count * 8 >= 424 else { break }
            let cs = getString(bytes, start: 70, charCount: 7)
            let nm = getString(bytes, start: 112, charCount: 20)
            let type = Int(getUnsigned(bytes, start: 232, len: 8))
            let dest = getString(bytes, start: 302, charCount: 20)
            if !cs.isEmpty { v.callsign = cs }
            if !nm.isEmpty { v.name = nm }
            if type > 0 { v.shipType = type }
            if !dest.isEmpty { v.destination = dest }

        case 18:
            guard bytes.count * 8 >= 168 else { return nil }
            let sog = Int(getUnsigned(bytes, start: 46, len: 10))
            if sog < 1023 { v.speedKt = Double(sog) * 0.1 }
            let lonRaw = getSigned(bytes, start: 57, len: 28)
            let latRaw = getSigned(bytes, start: 85, len: 27)
            let lon = Double(lonRaw) / 600_000.0
            let lat = Double(latRaw) / 600_000.0
            if (-180.0...180.0).contains(lon) && (-90.0...90.0).contains(lat) && lonRaw != 0x6791AC0 && latRaw != 0x3412140 {
                v.longitude = lon
                v.latitude = lat
            }
            let cog = Int(getUnsigned(bytes, start: 112, len: 12))
            if cog < 3600 { v.courseDeg = Double(cog) * 0.1 }
            let hdg = Int(getUnsigned(bytes, start: 124, len: 9))
            if hdg < 360 { v.headingDeg = hdg }

        case 24:
            let partNo = Int(getUnsigned(bytes, start: 38, len: 2))
            if partNo == 0 && bytes.count * 8 >= 160 {
                let nm = getString(bytes, start: 40, charCount: 20)
                if !nm.isEmpty { v.name = nm }
            } else if partNo == 1 && bytes.count * 8 >= 168 {
                let type = Int(getUnsigned(bytes, start: 40, len: 8))
                let cs = getString(bytes, start: 90, charCount: 7)
                if type > 0 { v.shipType = type }
                if !cs.isEmpty { v.callsign = cs }
            }

        default:
            break
        }

        table[mmsi] = v
        return mmsi
    }
}

// MARK: - ACARS Message Parser

public enum AcarsParser {
    private static let labelMap: [String: String] = [
        "H1": "データリンク/位置・気象",
        "Q0": "リンクテスト",
        "QA": "出発時刻 (OUT)",
        "QB": "離陸時刻 (OFF)",
        "QC": "着陸時刻 (ON)",
        "QD": "到着時刻 (IN)",
        "SA": "メディアアドバイザリ",
        "SQ": "地上局ビーコン (SQ)",
        "_d": "応答確認 (ACK)",
        "10": "到着予定時刻 (ETA)",
        "15": "位置報告",
        "16": "気象要求",
        "20": "気象/運航情報",
        "44": "気象レポート",
        "5U": "気象データ要求",
        "80": "機体運航メッセージ",
        "B6": "ADS-C/CPDLC",
        "DF": "データリンク障害",
    ]

    public static func parseFrame(_ bytes: [UInt8], freqHz: UInt32, signalDbfs: Float, timestamp: Date = Date()) -> AcarsMessage? {
        // Expected: mode(1) + reg(7) + ack(1) + label(2) + blockId(1) + STX/text/ETX
        guard bytes.count >= 13 else { return nil }
        let modeChar = Character(UnicodeScalar(bytes[0] & 0x7F))
        let regRaw = String(bytes: bytes[1..<8].map { $0 & 0x7F }, encoding: .ascii) ?? ""
        let reg = regRaw.replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespaces)
        let label = String(bytes: bytes[9..<11].map { $0 & 0x7F }, encoding: .ascii) ?? ""
        let desc = labelMap[label] ?? "その他 (\(label))"

        var textStart = 12
        var flight = ""
        if bytes.count > 12 && (bytes[12] & 0x7F) == 0x02 { // STX
            textStart = 13
            let bid = bytes[11] & 0x7F
            let isDownlinkBlock = (bid >= 0x30 && bid <= 0x39) // '0'...'9'
            if bytes.count >= 23 && label != "SQ" && !reg.isEmpty && isDownlinkBlock { // downlink has msgNo(4) + flight(6)
                flight = (String(bytes: bytes[17..<23].map { $0 & 0x7F }, encoding: .ascii) ?? "")
                    .trimmingCharacters(in: .whitespaces)
                textStart = 23
            }
        }
        var textEnd = bytes.count
        if textEnd > textStart && ((bytes[textEnd - 1] & 0x7F) == 0x03 || (bytes[textEnd - 1] & 0x7F) == 0x17) {
            textEnd -= 1
        }
        var textBytes: [UInt8] = []
        if textEnd > textStart {
            for b in bytes[textStart..<textEnd] {
                let c = b & 0x7F
                if c == 0x0A || c == 0x0D || (c >= 0x20 && c <= 0x7E) {
                    textBytes.append(c)
                }
            }
        }
        let body = (String(bytes: textBytes, encoding: .ascii) ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return AcarsMessage(
            timestamp: timestamp,
            freqHz: freqHz,
            mode: String(modeChar),
            registration: reg.isEmpty ? (label == "SQ" ? "GROUND" : "UNKNOWN") : reg,
            label: label,
            labelDescription: desc,
            flightNumber: flight,
            text: body,
            signalDbfs: signalDbfs
        )
    }
}

// MARK: - ACARS Aircraft/Flight Stack Aggregator

public enum AcarsStackAggregator {
    public static func stackKey(for msg: AcarsMessage) -> String {
        let reg = msg.registration.uppercased()
        let flt = msg.flightNumber.uppercased()
        if !reg.isEmpty && reg != "UNKNOWN" && reg != "GROUND" {
            return "REG:\(reg)"
        }
        if !flt.isEmpty {
            return "FLT:\(flt)"
        }
        if msg.label == "SQ" {
            return "GROUND:SQ:\(msg.freqHz)"
        }
        return "MISC:\(reg):\(msg.label)"
    }

    public static func ingest(
        _ msg: AcarsMessage,
        into table: inout [String: AcarsAircraftStack],
        maxStacks: Int = 200,
        maxTextEntriesPerStack: Int = 50
    ) {
        let key = stackKey(for: msg)
        var stack = table[key] ?? AcarsAircraftStack(
            id: key,
            registration: msg.registration,
            flightNumber: msg.flightNumber,
            lastSeen: msg.timestamp,
            lastFreqHz: msg.freqHz,
            lastSignalDbfs: msg.signalDbfs,
            lastLabel: msg.label,
            lastLabelDescription: msg.labelDescription,
            totalCount: 0,
            labelCounts: [:],
            textEntries: []
        )

        stack.lastSeen = msg.timestamp
        stack.lastFreqHz = msg.freqHz
        stack.lastSignalDbfs = msg.signalDbfs
        stack.lastLabel = msg.label
        stack.lastLabelDescription = msg.labelDescription
        if !msg.flightNumber.isEmpty {
            stack.flightNumber = msg.flightNumber
        }
        if stack.registration == "UNKNOWN" && !msg.registration.isEmpty {
            stack.registration = msg.registration
        }
        stack.totalCount += 1
        stack.labelCounts[msg.label, default: 0] += 1

        if !msg.text.isEmpty {
            let entryId = "\(msg.label)|\(msg.text)"
            if let existingIdx = stack.textEntries.firstIndex(where: { $0.id == entryId }) {
                var entry = stack.textEntries.remove(at: existingIdx)
                entry.repeatCount += 1
                entry.timestamp = msg.timestamp
                entry.freqHz = msg.freqHz
                entry.signalDbfs = msg.signalDbfs
                stack.textEntries.insert(entry, at: 0)
            } else {
                let entry = AcarsTextEntry(
                    id: entryId,
                    timestamp: msg.timestamp,
                    freqHz: msg.freqHz,
                    label: msg.label,
                    labelDescription: msg.labelDescription,
                    text: msg.text,
                    signalDbfs: msg.signalDbfs,
                    repeatCount: 1
                )
                stack.textEntries.insert(entry, at: 0)
                if stack.textEntries.count > maxTextEntriesPerStack {
                    stack.textEntries.removeLast(stack.textEntries.count - maxTextEntriesPerStack)
                }
            }
        }

        table[key] = stack

        if table.count > maxStacks {
            if let oldestKey = table.values.min(by: { $0.lastSeen < $1.lastSeen })?.id {
                table.removeValue(forKey: oldestKey)
            }
        }
    }
}

// MARK: - VDL Mode 2 (AVLC / ACARS-over-AVLC / XID) Parser

public enum Vdl2Parser {
    private static let sFrames = ["RR", "RNR", "REJ", "SREJ"]
    private static let uCmd: [Int: String] = [
        0x00: "UI", 0x01: "SIM", 0x03: "SARM", 0x04: "UP", 0x07: "SABM",
        0x08: "DISC", 0x0B: "SARME", 0x0F: "SABME", 0x10: "SNRM",
        0x13: "RSET", 0x17: "XID", 0x1B: "SNRME", 0x1C: "TEST",
    ]
    private static let uRsp: [Int: String] = [
        0x00: "UI", 0x01: "RIM", 0x03: "DM", 0x08: "RD", 0x0C: "UA",
        0x11: "FRMR", 0x17: "XID", 0x1C: "TEST",
    ]

    private static func revBits(_ val: UInt32, _ count: Int) -> UInt32 {
        var v = val
        var out: UInt32 = 0
        for _ in 0..<count {
            out = (out << 1) | (v & 1)
            v >>= 1
        }
        return out
    }

    private static func decodeAvlcAddress(_ slice: ArraySlice<UInt8>) -> (type: UInt32, hex: String, label: String) {
        let i = slice.startIndex
        let b0 = UInt32(slice[i])
        let b1 = UInt32(slice[i + 1])
        let b2 = UInt32(slice[i + 2])
        let b3 = UInt32(slice[i + 3])
        let raw = (revBits(b0 >> 2, 6) << 21)
            | (revBits(b1 >> 1, 7) << 14)
            | (revBits(b2 >> 1, 7) << 7)
            | revBits(b3 >> 1, 7)
        let type = (raw >> 24) & 0x07
        let addr24 = raw & 0xFFFFFF
        let hex = String(format: "%06X", addr24)
        let label: String
        switch type {
        case 1: label = "Aircraft"
        case 4, 5: label = "Ground"
        case 7: label = "All"
        default: label = "T\(type)"
        }
        return (type, hex, label)
    }

    private static func classifyControl(_ ctrl: UInt8, isResponse: Bool) -> String {
        if (ctrl & 0x01) == 0 {
            let ns = (ctrl >> 1) & 0x07
            let nr = (ctrl >> 5) & 0x07
            return "I(\(ns),\(nr))"
        } else if (ctrl & 0x02) == 0 {
            let nr = (ctrl >> 5) & 0x07
            let kind = sFrames[Int((ctrl >> 2) & 0x03)]
            return "\(kind)(\(nr))"
        } else {
            let code = Int(((ctrl >> 3) & 0x1C) | ((ctrl >> 2) & 0x03))
            let table = isResponse ? uRsp : uCmd
            return table[code] ?? String(format: "U:%02X", code)
        }
    }

    private static func summarizeXid(_ payload: [UInt8]) -> String {
        // Basic XID TLV scan (skip 0x82 + GI + GL header) to extract airport / ground station ASCII tokens
        var tokens: [String] = []
        var cur: [UInt8] = []
        for b in payload {
            if (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39) {
                cur.append(b)
            } else {
                if cur.count >= 4 {
                    if let s = String(bytes: cur, encoding: .ascii) {
                        tokens.append(s)
                    }
                }
                cur.removeAll(keepingCapacity: true)
            }
        }
        if cur.count >= 4, let s = String(bytes: cur, encoding: .ascii) {
            tokens.append(s)
        }
        if let gs = tokens.first(where: { $0.count == 4 && $0.allSatisfy { $0.isLetter && $0.isUppercase } }) {
            return "XID ハンドシェイク / 地上局 \(gs)"
        }
        if !tokens.isEmpty {
            return "XID (\(tokens.prefix(2).joined(separator: " ")))"
        }
        return "XID リンク設定 (\(payload.count) B)"
    }

    public static func parseAvlcFrame(
        _ bytes: [UInt8],
        freqHz: UInt32,
        signalDbfs: Float,
        ppm: Float,
        timestamp: Date = Date()
    ) -> Vdl2Message? {
        guard bytes.count >= 9 else { return nil }
        let dst = decodeAvlcAddress(bytes[0..<4])
        let src = decodeAvlcAddress(bytes[4..<8])
        let isOnGround = (bytes[0] & 0x02) != 0
        let isResponse = (bytes[4] & 0x02) != 0
        let ctrl = bytes[8]
        let frameType = classifyControl(ctrl, isResponse: isResponse)
        let fromAircraft = (src.type == 1)
        let info = bytes.count > 9 ? Array(bytes[9...]) : []

        var isAcars = false
        var isXid = false
        var acarsMsg: AcarsMessage? = nil
        var summary = "AVLC \(frameType)"

        // ACARS over AVLC (0xFF 0xFF 0x01 + standard ARINC 618 body + BCS(2) + DEL(0x7F))
        if info.count >= 16 && info[0] == 0xFF && info[1] == 0xFF && (info[2] & 0x7F) == 0x01 {
            var acarsBody = Array(info[3...])
            if acarsBody.last == 0x7F {
                acarsBody.removeLast()
            }
            if acarsBody.count >= 16 {
                let etxIdx = acarsBody.count - 3
                let term = acarsBody[etxIdx] & 0x7F
                if term == 0x03 || term == 0x17 {
                    acarsBody.removeLast(2)
                }
            }
            if let parsed = AcarsParser.parseFrame(acarsBody, freqHz: freqHz, signalDbfs: signalDbfs, timestamp: timestamp) {
                isAcars = true
                acarsMsg = parsed
                summary = "\(parsed.label) · \(parsed.labelDescription)"
            }
        } else if info.count >= 1 && info[0] == 0x82 {
            isXid = true
            summary = summarizeXid(info)
        } else if !info.isEmpty {
            summary = "AVLC \(frameType) (\(info.count) B)"
        }

        let hexPreview = info.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")

        return Vdl2Message(
            timestamp: timestamp,
            freqHz: freqHz,
            signalDbfs: signalDbfs,
            ppm: ppm,
            srcHex: src.hex,
            dstHex: dst.hex,
            srcType: src.label,
            dstType: dst.label,
            fromAircraft: fromAircraft,
            isResponse: isResponse,
            isOnGround: isOnGround,
            frameType: frameType,
            isAcars: isAcars,
            isXid: isXid,
            acars: acarsMsg,
            summary: summary,
            rawHexPreview: hexPreview
        )
    }
}

// MARK: - NAVTEX Bulletin Accumulator

public final class NavtexAccumulator {
    public private(set) var liveText: String = ""
    public private(set) var messages: [NavtexMessage] = []

    private var scanBuffer: String = ""
    private var isJapanese: Bool = false

    private static let japanStations: [Character: String] = [
        "G": "小樽",
        "H": "釧路",
        "I": "横浜",
        "J": "門司",
        "K": "那覇",
    ]

    private static let subjects: [Character: String] = [
        "A": "航行警報",
        "B": "気象警報",
        "C": "流氷報告",
        "D": "捜索救助",
        "E": "気象予報",
        "F": "水先案内",
        "G": "AIS/GNSS",
        "H": "LORAN",
        "I": "未使用",
        "J": "SATNAV",
        "K": "電子航法",
        "L": "航行警報(追加)",
    ]

    public init() {}

    public func reset(isJapanese: Bool) {
        self.isJapanese = isJapanese
        liveText = ""
        scanBuffer = ""
        messages.removeAll()
    }

    public func setJapanese(_ flag: Bool) {
        isJapanese = flag
    }

    @discardableResult
    public func append(_ chunk: String, at date: Date = Date()) -> NavtexMessage? {
        liveText.append(chunk)
        if liveText.count > 12_000 {
            liveText = String(liveText.suffix(10_000))
        }
        scanBuffer.append(chunk)
        if scanBuffer.count > 8_000 {
            scanBuffer = String(scanBuffer.suffix(6_000))
        }

        // Extract complete "ZCZC <B1B2B3B4> ... NNNN" bulletin
        guard let startRange = scanBuffer.range(of: "ZCZC") else { return nil }
        guard let endRange = scanBuffer.range(of: "NNNN", range: startRange.upperBound..<scanBuffer.endIndex) else {
            return nil
        }

        let raw = String(scanBuffer[startRange.upperBound..<endRange.lowerBound])
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        scanBuffer.removeSubrange(scanBuffer.startIndex..<endRange.upperBound)

        let lines = raw.components(separatedBy: "\n")
        let firstLine = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let headerCode: String
        let body: String
        if let token = firstLine.split(separator: " ").first, token.count == 4 {
            headerCode = String(token)
            let restFirst = firstLine.dropFirst(4).trimmingCharacters(in: .whitespaces)
            let restLines = (restFirst.isEmpty ? [] : [restFirst]) + lines.dropFirst()
            body = restLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            headerCode = "----"
            body = raw
        }

        let chars = Array(headerCode)
        let stName = chars.count >= 1 ? (Self.japanStations[chars[0]] ?? "局 \(chars[0])") : "不明"
        let sbName = chars.count >= 2 ? (Self.subjects[chars[1]] ?? "その他 (\(chars[1]))") : "不明"

        let msg = NavtexMessage(
            headerCode: headerCode,
            stationName: stName,
            subjectName: sbName,
            body: body,
            receivedAt: date,
            isJapanese: isJapanese
        )
        messages.insert(msg, at: 0)
        if messages.count > 100 {
            messages.removeLast(messages.count - 100)
        }
        return msg
    }
}
