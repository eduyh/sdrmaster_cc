import Foundation

// MARK: - AX.25 / APRS Parser

public enum AprsParser {
    /// Parses a CRC-verified AX.25 UI/I frame (without trailing 2-byte FCS).
    public static func parseAx25Frame(
        _ bytes: [UInt8],
        baudRate: Int,
        freqHz: UInt32,
        rssiDbfs: Float,
        timestamp: Date = Date()
    ) -> AprsPacket? {
        guard bytes.count >= 16 else { return nil }
        let dest = decodeAx25Call(bytes, offset: 0).call
        let src = decodeAx25Call(bytes, offset: 7)
        var offset = 14
        var pathParts: [String] = []
        var endAddr = (src.isLast)

        while !endAddr && offset + 7 <= bytes.count && pathParts.count < 8 {
            let digi = decodeAx25Call(bytes, offset: offset)
            let hBit = (bytes[offset + 6] & 0x80) != 0 ? "*" : ""
            if !digi.call.isEmpty {
                pathParts.append(digi.call + hBit)
            }
            endAddr = digi.isLast
            offset += 7
        }

        guard endAddr, offset + 1 <= bytes.count else { return nil }
        // Control byte (0x03 for UI) and optional PID (0xF0 for no Layer-3)
        let ctrl = bytes[offset]
        offset += 1
        if (ctrl & 0x01) == 0 || ctrl == 0x03 || ctrl == 0x13 {
            if offset < bytes.count {
                offset += 1 // skip PID
            }
        }
        guard offset <= bytes.count else { return nil }
        let infoBytes = bytes[offset...]
        let info = String(bytes: infoBytes, encoding: .isoLatin1)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\r\n\0")) ?? ""

        return parseAprsPayload(
            source: src.call,
            destination: dest,
            path: pathParts.joined(separator: ","),
            info: info,
            baudRate: baudRate,
            freqHz: freqHz,
            rssiDbfs: rssiDbfs,
            timestamp: timestamp
        )
    }

    /// Parses a TNC2-formatted APRS line such as "AE5PL-T>API282,DSTAR*:!3302.39N/09644.66W>/."
    public static func parseTnc2String(
        _ line: String,
        baudRate: Int = 4800,
        freqHz: UInt32 = 0,
        rssiDbfs: Float = -90,
        timestamp: Date = Date(),
        depth: Int = 0
    ) -> AprsPacket? {
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n "))
        guard let gtIdx = trimmed.firstIndex(of: ">"),
              let colonIdx = trimmed[gtIdx...].firstIndex(of: ":") else {
            return nil
        }
        let source = String(trimmed[..<gtIdx]).trimmingCharacters(in: .whitespaces)
        let routeStr = String(trimmed[trimmed.index(after: gtIdx)..<colonIdx])
        let info = String(trimmed[trimmed.index(after: colonIdx)...])
        guard !source.isEmpty else { return nil }

        let routeParts = routeStr.split(separator: ",", omittingEmptySubsequences: true).map(String.init)
        let dest = routeParts.first ?? ""
        let path = routeParts.dropFirst().joined(separator: ",")

        return parseAprsPayload(
            source: source,
            destination: dest,
            path: path,
            info: info,
            baudRate: baudRate,
            freqHz: freqHz,
            rssiDbfs: rssiDbfs,
            timestamp: timestamp,
            depth: depth
        )
    }

    public static func parseAprsPayload(
        source: String,
        destination: String,
        path: String,
        info: String,
        baudRate: Int,
        freqHz: UInt32,
        rssiDbfs: Float,
        timestamp: Date = Date(),
        depth: Int = 0
    ) -> AprsPacket {
        var packetType = "DATA"
        var lat: Double? = nil
        var lon: Double? = nil
        var altM: Double? = nil
        var spdKt: Double? = nil
        var crsDeg: Double? = nil
        var symbol = ""
        var comment = info
        var viaIgate: String? = nil

        if let first = info.first {
            switch first {
            case "!", "=", "/", "@":
                packetType = "POS"
                let body = String(info.dropFirst())
                let posStr: String
                if (first == "/" || first == "@") && body.count >= 7 {
                    posStr = String(body.dropFirst(7))
                } else {
                    posStr = body
                }
                if let p = parseUncompressedPos(posStr) {
                    lat = p.lat
                    lon = p.lon
                    symbol = p.symbol
                    comment = p.rest
                    if let sc = parseCourseSpeed(p.rest) {
                        crsDeg = sc.courseDeg
                        spdKt = sc.speedKt
                    }
                    altM = parseAltitudeMeters(p.rest)
                } else if let c = parseCompressedPos(posStr) {
                    lat = c.lat
                    lon = c.lon
                    symbol = c.symbol
                    crsDeg = c.courseDeg
                    spdKt = c.speedKt
                    altM = c.altitudeM ?? parseAltitudeMeters(c.rest)
                    comment = c.rest
                }

            case "`", "'":
                packetType = "Mic-E"
                if let m = parseMicE(destination: destination, info: info) {
                    lat = m.lat
                    lon = m.lon
                    spdKt = m.speedKt
                    crsDeg = m.courseDeg
                    altM = m.altitudeM
                    symbol = m.symbol
                    comment = m.comment
                }

            case ";":
                packetType = "OBJ"
                if info.count >= 18 {
                    let afterName = String(info.dropFirst(18)) // ';' + 9 name + '*'/'_' + 7 timestamp
                    if let p = parseUncompressedPos(afterName) {
                        lat = p.lat; lon = p.lon; symbol = p.symbol; comment = p.rest
                        altM = parseAltitudeMeters(p.rest)
                    } else if let c = parseCompressedPos(afterName) {
                        lat = c.lat; lon = c.lon; symbol = c.symbol; comment = c.rest
                        altM = c.altitudeM
                    }
                }

            case ")":
                packetType = "ITEM"
                if let ex = info.dropFirst().firstIndex(where: { $0 == "!" || $0 == "_" }) {
                    let afterFlag = String(info[info.index(after: ex)...])
                    if let p = parseUncompressedPos(afterFlag) {
                        lat = p.lat; lon = p.lon; symbol = p.symbol; comment = p.rest
                    } else if let c = parseCompressedPos(afterFlag) {
                        lat = c.lat; lon = c.lon; symbol = c.symbol; comment = c.rest
                    }
                }

            case ":":
                packetType = "MSG"
                comment = String(info.dropFirst())

            case ">":
                packetType = "STATUS"
                comment = String(info.dropFirst())

            case "_":
                packetType = "WX"
                comment = String(info.dropFirst())

            case "}":
                if depth < 3 {
                    let outerTnc2 = path.isEmpty ? "\(source)>\(destination):\(info)" : "\(source)>\(destination),\(path):\(info)"
                    let innerTnc2 = String(info.dropFirst())
                    if let inner = parseTnc2String(
                        innerTnc2,
                        baudRate: baudRate,
                        freqHz: freqHz,
                        rssiDbfs: rssiDbfs,
                        timestamp: timestamp,
                        depth: depth + 1
                    ) {
                        return AprsPacket(
                            timestamp: timestamp,
                            source: inner.source,
                            destination: inner.destination,
                            path: inner.path,
                            info: inner.info,
                            packetType: inner.packetType,
                            baudRate: baudRate,
                            freqHz: freqHz,
                            rssiDbfs: rssiDbfs,
                            latitude: inner.latitude,
                            longitude: inner.longitude,
                            altitudeM: inner.altitudeM,
                            speedKt: inner.speedKt,
                            courseDeg: inner.courseDeg,
                            symbol: inner.symbol,
                            comment: inner.comment,
                            viaIgate: source.isEmpty ? inner.viaIgate : source,
                            rawTnc2: outerTnc2
                        )
                    } else {
                        packetType = "3RD"
                        comment = innerTnc2.trimmingCharacters(in: .whitespaces)
                        viaIgate = source.isEmpty ? nil : source
                    }
                } else {
                    packetType = "3RD"
                    comment = String(info.dropFirst()).trimmingCharacters(in: .whitespaces)
                    viaIgate = source.isEmpty ? nil : source
                }

            default:
                break
            }
        }

        if packetType == "POS" && (comment.contains("t") && comment.contains("g") && comment.contains("h")) {
            packetType = "WX"
        }

        return AprsPacket(
            timestamp: timestamp,
            source: source,
            destination: destination,
            path: path,
            info: info,
            packetType: packetType,
            baudRate: baudRate,
            freqHz: freqHz,
            rssiDbfs: rssiDbfs,
            latitude: lat,
            longitude: lon,
            altitudeM: altM,
            speedKt: spdKt,
            courseDeg: crsDeg,
            symbol: symbol,
            comment: comment.trimmingCharacters(in: .whitespaces),
            viaIgate: viaIgate
        )
    }

    private static func decodeAx25Call(_ bytes: [UInt8], offset: Int) -> (call: String, isLast: Bool) {
        guard offset + 7 <= bytes.count else { return ("", true) }
        var chars = ""
        for i in 0..<6 {
            let b = (bytes[offset + i] >> 1) & 0x7F
            if b >= 0x20 && b <= 0x7E {
                chars.append(Character(UnicodeScalar(b)))
            }
        }
        let base = chars.trimmingCharacters(in: .whitespaces)
        let ssidByte = bytes[offset + 6]
        let ssid = Int((ssidByte >> 1) & 0x0F)
        let isLast = (ssidByte & 0x01) != 0
        let call = (ssid > 0 && !base.isEmpty) ? "\(base)-\(ssid)" : base
        return (call, isLast)
    }

    private static func parseUncompressedPos(_ s: String) -> (lat: Double, lon: Double, symbol: String, rest: String)? {
        let arr = Array(s)
        guard arr.count >= 19 else { return nil }
        // DDMM.hhN/DDDMM.hhW$
        let latHem = arr[7]
        let lonHem = arr[17]
        guard (latHem == "N" || latHem == "S"), (lonHem == "E" || lonHem == "W") else { return nil }
        guard let latDeg = Double(String(arr[0..<2])),
              let latMin = Double(String(arr[2..<7]).replacingOccurrences(of: " ", with: "0")),
              let lonDeg = Double(String(arr[9..<12])),
              let lonMin = Double(String(arr[12..<17]).replacingOccurrences(of: " ", with: "0")) else {
            return nil
        }
        var lat = latDeg + latMin / 60.0
        var lon = lonDeg + lonMin / 60.0
        if latHem == "S" { lat = -lat }
        if lonHem == "W" { lon = -lon }
        let sym = "\(arr[8])\(arr[18])"
        let rest = arr.count > 19 ? String(arr[19...]) : ""
        return (lat, lon, sym, rest)
    }

    private static func parseCompressedPos(_ s: String) -> (lat: Double, lon: Double, symbol: String, courseDeg: Double?, speedKt: Double?, altitudeM: Double?, rest: String)? {
        let bytes = Array(s.utf8)
        guard bytes.count >= 13 else { return nil }
        let symTable = bytes[0]
        let validTable = symTable == UInt8(ascii: "/") || symTable == UInt8(ascii: "\\") ||
            (symTable >= UInt8(ascii: "A") && symTable <= UInt8(ascii: "Z")) ||
            (symTable >= UInt8(ascii: "0") && symTable <= UInt8(ascii: "9"))
        guard validTable else { return nil }

        for i in 1...8 {
            if bytes[i] < 33 || bytes[i] > 124 { return nil }
        }
        let y = Double(bytes[1] - 33) * 753_571.0 +
                Double(bytes[2] - 33) * 8_281.0 +
                Double(bytes[3] - 33) * 91.0 +
                Double(bytes[4] - 33)
        let x = Double(bytes[5] - 33) * 753_571.0 +
                Double(bytes[6] - 33) * 8_281.0 +
                Double(bytes[7] - 33) * 91.0 +
                Double(bytes[8] - 33)
        let lat = 90.0 - y / 380_926.0
        let lon = -180.0 + x / 190_463.0
        guard abs(lat) <= 90.0 && abs(lon) <= 180.0 else { return nil }

        let sym = "\(Character(UnicodeScalar(bytes[0])))\(Character(UnicodeScalar(bytes[9])))"
        let cByte = bytes[10]
        let sByte = bytes[11]
        let tByte = bytes[12]
        var crs: Double? = nil
        var spd: Double? = nil
        var altM: Double? = nil
        if cByte >= 33 && cByte <= 122 && sByte >= 33 && sByte <= 122 && tByte >= 33 {
            let csType = (tByte - 33) & 0x18
            if csType == 0x10 {
                // Altitude in feet
                let exp = Double(Int(cByte - 33) * 91 + Int(sByte - 33))
                altM = pow(1.002, exp) * 0.3048
            } else {
                crs = Double(cByte - 33) * 4.0
                spd = pow(1.08, Double(sByte - 33)) - 1.0
            }
        }
        let rest = bytes.count > 13 ? String(bytes: bytes[13...], encoding: .isoLatin1) ?? "" : ""
        return (lat, lon, sym, crs, spd, altM, rest)
    }

    private static func parseMicE(destination: String, info: String) -> (lat: Double, lon: Double, speedKt: Double, courseDeg: Double, altitudeM: Double?, symbol: String, comment: String)? {
        let destClean = destination.split(separator: "-").first.map(String.init) ?? destination
        let dBytes = Array(destClean.utf8)
        let iBytes = Array(info.utf8)
        guard dBytes.count >= 6 && iBytes.count >= 9 else { return nil }

        var latDigits: [Int] = []
        var isNorth = false
        var lonOffset = 0
        var isWest = false

        for idx in 0..<6 {
            let c = dBytes[idx]
            let digit: Int
            let high: Bool
            switch c {
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                digit = Int(c - UInt8(ascii: "0")); high = false
            case UInt8(ascii: "A")...UInt8(ascii: "J"):
                digit = Int(c - UInt8(ascii: "A")); high = false
            case UInt8(ascii: "K"):
                digit = 0; high = false
            case UInt8(ascii: "L"):
                digit = 0; high = false
            case UInt8(ascii: "P")...UInt8(ascii: "Y"):
                digit = Int(c - UInt8(ascii: "P")); high = true
            case UInt8(ascii: "Z"):
                digit = 0; high = true
            default:
                return nil
            }
            latDigits.append(digit)
            if idx == 3 { isNorth = high }
            if idx == 4 { lonOffset = high ? 100 : 0 }
            if idx == 5 { isWest = high }
        }

        let latDeg = Double(latDigits[0] * 10 + latDigits[1])
        let latMin = Double(latDigits[2] * 10 + latDigits[3]) + Double(latDigits[4] * 10 + latDigits[5]) / 100.0
        var lat = latDeg + latMin / 60.0
        if !isNorth { lat = -lat }

        var lonDeg = Int(iBytes[1]) - 28 + lonOffset
        if lonDeg >= 180 && lonDeg <= 189 { lonDeg -= 80 }
        else if lonDeg >= 190 && lonDeg <= 199 { lonDeg -= 190 }

        var lonMinWhole = Int(iBytes[2]) - 28
        if lonMinWhole >= 60 { lonMinWhole -= 60 }
        let lonHun = Int(iBytes[3]) - 28
        var lon = Double(lonDeg) + (Double(lonMinWhole) + Double(lonHun) / 100.0) / 60.0
        if isWest { lon = -lon }

        guard abs(lat) <= 90.0 && abs(lon) <= 180.0 else { return nil }

        let sp = Int(iBytes[4]) - 28
        let dc = Int(iBytes[5]) - 28
        let se = Int(iBytes[6]) - 28
        var speed = sp * 10 + dc / 10
        var course = (dc % 10) * 100 + se
        if speed >= 800 { speed -= 800 }
        if course >= 400 { course -= 400 }

        let sym = "\(Character(UnicodeScalar(iBytes[8])))\(Character(UnicodeScalar(iBytes[7])))"
        let restBytes = iBytes.count > 9 ? Array(iBytes[9...]) : []
        var altM: Double? = nil
        var commentBytes = restBytes

        if restBytes.count >= 4 && restBytes[3] == UInt8(ascii: "}") {
            let a = Int(restBytes[0]) - 33
            let b = Int(restBytes[1]) - 33
            let c = Int(restBytes[2]) - 33
            if a >= 0 && b >= 0 && c >= 0 {
                altM = Double(a * 8281 + b * 91 + c - 10000)
                commentBytes = Array(restBytes.dropFirst(4))
            }
        }
        let comment = String(bytes: commentBytes, encoding: .isoLatin1) ?? ""
        return (lat, lon, Double(speed), Double(course), altM, sym, comment)
    }

    private static func parseCourseSpeed(_ s: String) -> (courseDeg: Double, speedKt: Double)? {
        let arr = Array(s)
        guard arr.count >= 7, arr[3] == "/" else { return nil }
        guard let c = Double(String(arr[0..<3])), let sp = Double(String(arr[4..<7])),
              c >= 0 && c <= 360 && sp >= 0 else {
            return nil
        }
        return (c, sp)
    }

    private static func parseAltitudeMeters(_ s: String) -> Double? {
        guard let range = s.range(of: "/A=") else { return nil }
        let start = range.upperBound
        guard s.distance(from: start, to: s.endIndex) >= 6 else { return nil }
        let numStr = String(s[start..<s.index(start, offsetBy: 6)])
        guard let feet = Double(numStr) else { return nil }
        return feet * 0.3048
    }
}

// MARK: - D-PRS (GPS-A & NMEA) Parser

public enum DprsParser {
    /// CRC-16-CCITT used by AX.25 and D-PRS GPS-A (poly 0x8408, init 0xFFFF, final XOR 0xFFFF).
    public static func crc16Ccitt(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0x8408
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFF
    }

    /// Parses a GPS-A frame: `$$CRCxxxx,<TNC2-APRS>` (verifies CRC-16 including trailing `\r`).
    public static func parseGpsA(_ rawLineWithCR: String, freqHz: UInt32 = 0, timestamp: Date = Date()) -> AprsPacket? {
        guard rawLineWithCR.hasPrefix("$$CRC"), rawLineWithCR.count >= 12 else { return nil }
        let afterPrefix = rawLineWithCR.dropFirst(5)
        guard let commaIdx = afterPrefix.firstIndex(of: ",") else { return nil }
        let hexStr = String(afterPrefix[..<commaIdx])
        guard hexStr.count == 4, let expectedCrc = UInt16(hexStr, radix: 16) else { return nil }

        var payloadStr = String(afterPrefix[afterPrefix.index(after: commaIdx)...])
        if !payloadStr.hasSuffix("\r") {
            payloadStr = payloadStr.trimmingCharacters(in: CharacterSet(charactersIn: "\n")) + "\r"
        }
        let payloadBytes = Array(payloadStr.utf8)
        let calcCrc = crc16Ccitt(payloadBytes[...])
        guard calcCrc == expectedCrc else { return nil }

        return AprsParser.parseTnc2String(payloadStr, baudRate: 4800, freqHz: freqHz, timestamp: timestamp)
    }

    /// Verifies NMEA-0183 `*HH` XOR checksum and parses GGA/RMC sentences.
    public static func parseNmea(_ line: String) -> (sentence: String, lat: Double, lon: Double, altitudeM: Double?, speedKt: Double?, courseDeg: Double?)? {
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n "))
        guard trimmed.hasPrefix("$"), let starIdx = trimmed.lastIndex(of: "*") else { return nil }
        let body = trimmed[trimmed.index(after: trimmed.startIndex)..<starIdx]
        let hexStr = String(trimmed[trimmed.index(after: starIdx)...])
        guard hexStr.count >= 2, let expected = UInt8(hexStr.prefix(2), radix: 16) else { return nil }

        var xor: UInt8 = 0
        for b in body.utf8 { xor ^= b }
        guard xor == expected else { return nil }

        let fields = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let kind = fields.first else { return nil }

        if (kind == "GPGGA" || kind == "GNGGA") && fields.count >= 10 {
            guard let lat = parseNmeaCoord(fields[2], hem: fields[3], degDigits: 2),
                  let lon = parseNmeaCoord(fields[4], hem: fields[5], degDigits: 3) else {
                return nil
            }
            let fix = Int(fields[6]) ?? 0
            guard fix > 0 else { return nil }
            let alt = Double(fields[9])
            return (kind, lat, lon, alt, nil, nil)
        }

        if (kind == "GPRMC" || kind == "GNRMC") && fields.count >= 9 {
            guard fields[2] == "A",
                  let lat = parseNmeaCoord(fields[3], hem: fields[4], degDigits: 2),
                  let lon = parseNmeaCoord(fields[5], hem: fields[6], degDigits: 3) else {
                return nil
            }
            let spd = Double(fields[7])
            let crs = Double(fields[8])
            return (kind, lat, lon, nil, spd, crs)
        }

        return nil
    }

    private static func parseNmeaCoord(_ value: String, hem: String, degDigits: Int) -> Double? {
        guard value.count > degDigits + 2 else { return nil }
        let splitIdx = value.index(value.startIndex, offsetBy: degDigits)
        guard let deg = Double(value[..<splitIdx]),
              let min = Double(value[splitIdx...]) else {
            return nil
        }
        var coord = deg + min / 60.0
        if hem == "S" || hem == "W" { coord = -coord }
        return coord
    }
}

public final class DprsStreamAccumulator {
    private var buffer = Data()

    public init() {}

    public func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    /// Appends raw `kind=0` slow-data bytes and returns complete CR/LF-terminated lines (preserving `\r` for GPS-A CRC).
    public func append(_ bytes: [UInt8]) -> [String] {
        var lines: [String] = []
        for b in bytes {
            if b == 0 { continue }
            buffer.append(b)
            if b == 0x0D || b == 0x0A { // \r or \n
                if buffer.count >= 6 {
                    if let line = String(data: buffer, encoding: .isoLatin1) {
                        lines.append(line)
                    }
                }
                buffer.removeAll(keepingCapacity: true)
            }
            if buffer.count > 300 {
                buffer.removeAll(keepingCapacity: true)
            }
        }
        return lines
    }
}
