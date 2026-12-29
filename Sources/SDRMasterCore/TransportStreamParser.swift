import Foundation

public struct ProgramInfo: Codable, Equatable, Sendable {
    public var eventId: UInt16
    public var title: String
    public var detail: String
    public var startTime: Date?
    public var durationSeconds: Int

    public init(eventId: UInt16 = 0, title: String = "", detail: String = "", startTime: Date? = nil, durationSeconds: Int = 0) {
        self.eventId = eventId
        self.title = title
        self.detail = detail
        self.startTime = startTime
        self.durationSeconds = durationSeconds
    }

    public var timeRangeString: String {
        guard let start = startTime else { return "" }
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Tokyo")
        df.dateFormat = "HH:mm"
        let startStr = df.string(from: start)
        if durationSeconds > 0 {
            let end = start.addingTimeInterval(TimeInterval(durationSeconds))
            return "\(startStr) - \(df.string(from: end))"
        }
        return startStr
    }
}

public struct TsMetadataSnapshot: Equatable, Sendable {
    public var serviceName: String = ""
    public var networkName: String = ""
    public var serviceId: UInt16 = 0
    public var pmtPid: UInt16? = nil
    public var videoPid: UInt16? = nil
    public var audioPid: UInt16? = nil
    public var captionPid: UInt16? = nil
    public var presentProgram: ProgramInfo? = nil
    public var followingProgram: ProgramInfo? = nil
    public var schedulePrograms: [ProgramInfo] = []

    public init() {}
}

/// Parses MPEG-2 TS PSI/SI tables for Japanese ISDB-T 1seg:
/// - PAT (0x0000) -> prefers 1seg PMT PIDs (0x1FC8..0x1FCF)
/// - PMT -> discovers H.264 video (0x1B), AAC audio (0x0F/0x11), ARIB caption (0x06 / component_tag 0x87 / data_component_id 0x0012)
/// - SDT (0x0011, table_id 0x42) -> station/service name
/// - L-EIT (0x0027, table_id 0x4E; fallback 0x0012) -> present & following program info
public final class TransportStreamParser {
    public var onMetadataUpdated: ((TsMetadataSnapshot) -> Void)?
    public var onCaptionPesPacket: ((Data) -> Void)?

    public private(set) var snapshot = TsMetadataSnapshot()

    private struct SectionBuffer {
        var data = Data()
        var expectedLen = 0
        var active = false
    }

    private var sectionBuffers: [UInt16: SectionBuffer] = [:]
    private var captionPesBuf = Data()
    private var captionPesActive = false
    private var pmtPids: Set<UInt16> = []
    private let lock = NSLock()

    public init() {}

    public func reset() {
        lock.lock()
        snapshot = TsMetadataSnapshot()
        sectionBuffers.removeAll()
        captionPesBuf.removeAll()
        captionPesActive = false
        pmtPids.removeAll()
        lock.unlock()
    }

    public func feedPacket(_ pkt: UnsafeBufferPointer<UInt8>) {
        guard pkt.count == 188, pkt[0] == 0x47 else { return }

        let pusi = (pkt[1] & 0x40) != 0
        let pid = (UInt16(pkt[1] & 0x1F) << 8) | UInt16(pkt[2])
        let afc = (pkt[3] >> 4) & 0x03
        if afc == 0 || afc == 2 { return } // no payload

        var payloadStart = 4
        if afc == 3 {
            let adLen = Int(pkt[4])
            payloadStart = 5 + adLen
        }
        guard payloadStart < 188 else { return }

        lock.lock()
        let captionPid = snapshot.captionPid
        let isPmt = pmtPids.contains(pid) || (pid >= 0x1FC8 && pid <= 0x1FCF)
        lock.unlock()

        if let cPid = captionPid, pid == cPid {
            feedCaptionPes(pkt: pkt, start: payloadStart, pusi: pusi)
            return
        }

        if pid == 0x0000 || pid == 0x0011 || pid == 0x0027 || pid == 0x0012 || isPmt {
            feedPsi(pid: pid, pkt: pkt, start: payloadStart, pusi: pusi)
        }
    }

    private func feedCaptionPes(pkt: UnsafeBufferPointer<UInt8>, start: Int, pusi: Bool) {
        var callbackData: Data? = nil
        lock.lock()
        if pusi {
            if captionPesActive && captionPesBuf.count >= 6 {
                let prevLen = (Int(captionPesBuf[4]) << 8) | Int(captionPesBuf[5])
                if prevLen == 0 {
                    callbackData = captionPesBuf
                }
            }
            captionPesBuf.removeAll(keepingCapacity: true)
            captionPesActive = true
        }
        if captionPesActive {
            captionPesBuf.append(contentsOf: pkt[start..<188])
            if captionPesBuf.count >= 6 {
                if captionPesBuf[0] == 0x00 && captionPesBuf[1] == 0x00 && captionPesBuf[2] == 0x01 {
                    let pesLen = (Int(captionPesBuf[4]) << 8) | Int(captionPesBuf[5])
                    if pesLen > 0 && captionPesBuf.count >= 6 + pesLen {
                        callbackData = Data(captionPesBuf.prefix(6 + pesLen))
                        captionPesBuf.removeAll(keepingCapacity: true)
                        captionPesActive = false
                    }
                } else {
                    // Resync on next PUSI
                    captionPesBuf.removeAll(keepingCapacity: true)
                    captionPesActive = false
                }
            }
        }
        lock.unlock()

        if let d = callbackData {
            onCaptionPesPacket?(d)
        }
    }

    private func feedPsi(pid: UInt16, pkt: UnsafeBufferPointer<UInt8>, start: Int, pusi: Bool) {
        var pos = start
        var buf = sectionBuffers[pid] ?? SectionBuffer()

        if pusi {
            let pointerField = Int(pkt[pos])
            pos += 1
            // Finish any previous section spanning into this packet
            if buf.active && pointerField > 0 && pos + pointerField <= 188 {
                buf.data.append(contentsOf: pkt[pos..<(pos + pointerField)])
                if buf.expectedLen > 0 && buf.data.count >= buf.expectedLen {
                    let sec = Data(buf.data.prefix(buf.expectedLen))
                    processSection(pid: pid, sec: sec)
                }
            }
            pos += pointerField
            buf.data.removeAll(keepingCapacity: true)
            buf.expectedLen = 0
            buf.active = true
        }

        while buf.active && pos < 188 {
            if pkt[pos] == 0xFF && buf.data.isEmpty {
                // Stuffing bytes for rest of TS packet
                buf.active = false
                break
            }
            if buf.data.count < 3 {
                let take = min(3 - buf.data.count, 188 - pos)
                buf.data.append(contentsOf: pkt[pos..<(pos + take)])
                pos += take
                if buf.data.count == 3 {
                    let secLen = (Int(buf.data[1] & 0x0F) << 8) | Int(buf.data[2])
                    buf.expectedLen = 3 + secLen
                    if buf.expectedLen > 4096 || buf.expectedLen < 7 {
                        buf.active = false
                        buf.data.removeAll(keepingCapacity: true)
                        break
                    }
                }
            }
            if buf.expectedLen > 0 && buf.data.count < buf.expectedLen && pos < 188 {
                let take = min(buf.expectedLen - buf.data.count, 188 - pos)
                buf.data.append(contentsOf: pkt[pos..<(pos + take)])
                pos += take
            }
            if buf.expectedLen > 0 && buf.data.count >= buf.expectedLen {
                let sec = Data(buf.data.prefix(buf.expectedLen))
                processSection(pid: pid, sec: sec)
                buf.data.removeAll(keepingCapacity: true)
                buf.expectedLen = 0
                // Check if another section starts immediately in the same TS packet
                if pos >= 188 || pkt[pos] == 0xFF {
                    buf.active = false
                }
            }
        }

        sectionBuffers[pid] = buf
    }

    private func processSection(pid: UInt16, sec: Data) {
        guard sec.count >= 8 else { return }
        let bytes = [UInt8](sec)
        guard Self.verifyCrc32(bytes) else { return }
        let tableId = bytes[0]

        var updated: TsMetadataSnapshot? = nil

        lock.lock()
        let before = snapshot
        switch tableId {
        case 0x00 where pid == 0x0000:
            parsePat(bytes)
        case 0x02:
            parsePmt(pid: pid, bytes: bytes)
        case 0x42 where pid == 0x0011:
            parseSdt(bytes)
        case 0x4E where (pid == 0x0027 || pid == 0x0012):
            parseEit(bytes, isSchedule: false)
        case 0x50...0x5F where (pid == 0x0027 || pid == 0x0012):
            parseEit(bytes, isSchedule: true)
        default:
            break
        }
        if snapshot != before {
            updated = snapshot
        }
        lock.unlock()

        if let snap = updated {
            onMetadataUpdated?(snap)
        }
    }

    private func parsePat(_ b: [UInt8]) {
        // Header is 8 bytes, trailing CRC is 4 bytes
        var pos = 8
        let end = b.count - 4
        var fallbackPmt: UInt16? = nil
        var fallbackSid: UInt16 = 0
        while pos + 4 <= end {
            let sid = (UInt16(b[pos]) << 8) | UInt16(b[pos + 1])
            let pPid = (UInt16(b[pos + 2] & 0x1F) << 8) | UInt16(b[pos + 3])
            pos += 4
            if sid == 0 { continue } // NIT
            pmtPids.insert(pPid)
            if pPid >= 0x1FC8 && pPid <= 0x1FCF {
                snapshot.pmtPid = pPid
                snapshot.serviceId = sid
            } else if fallbackPmt == nil {
                fallbackPmt = pPid
                fallbackSid = sid
            }
        }
        if snapshot.pmtPid == nil, let fb = fallbackPmt {
            snapshot.pmtPid = fb
            snapshot.serviceId = fallbackSid
        }
    }

    private func parsePmt(pid: UInt16, bytes b: [UInt8]) {
        guard b.count >= 16 else { return }
        // Prefer 1seg partial reception PMT (0x1FC8..0x1FCF)
        if let cur = snapshot.pmtPid, cur >= 0x1FC8 && cur <= 0x1FCF && pid != cur {
            return
        }
        let sid = (UInt16(b[3]) << 8) | UInt16(b[4])
        let progInfoLen = (Int(b[10] & 0x0F) << 8) | Int(b[11])
        var pos = 12 + progInfoLen
        let end = b.count - 4
        guard pos <= end else { return }

        var vPid: UInt16?
        var aPid: UInt16?
        var cPid: UInt16?
        var cPidPreferred = false

        while pos + 5 <= end {
            let streamType = b[pos]
            let esPid = (UInt16(b[pos + 1] & 0x1F) << 8) | UInt16(b[pos + 2])
            let esInfoLen = (Int(b[pos + 3] & 0x0F) << 8) | Int(b[pos + 4])
            let descStart = pos + 5
            let descEnd = min(descStart + esInfoLen, end)

            switch streamType {
            case 0x1B: // H.264 video
                if vPid == nil { vPid = esPid }
            case 0x0F, 0x11: // AAC ADTS / LATM audio
                if aPid == nil { aPid = esPid }
            case 0x06: // Private data (check for ARIB STD-B24 C-profile caption!)
                var d = descStart
                var isCaption = false
                var isPreferred = false
                while d + 2 <= descEnd {
                    let tag = b[d]
                    let len = Int(b[d + 1])
                    if d + 2 + len > descEnd { break }
                    if tag == 0x52 && len >= 1 {
                        // Stream identifier descriptor: component_tag 0x87 = 1seg primary caption
                        let compTag = b[d + 2]
                        if compTag == 0x87 {
                            isCaption = true
                            isPreferred = true
                        } else if compTag == 0x30 || compTag == 0x38 {
                            isCaption = true
                        }
                    } else if tag == 0xFD && len >= 2 {
                        // Data component descriptor: 0x0012 = ARIB STD-B24 C-profile caption
                        let dcId = (UInt16(b[d + 2]) << 8) | UInt16(b[d + 3])
                        if dcId == 0x0012 {
                            isCaption = true
                            isPreferred = true
                        } else if dcId == 0x0008 {
                            isCaption = true
                        }
                    }
                    d += 2 + len
                }
                if isCaption && (cPid == nil || (isPreferred && !cPidPreferred)) {
                    cPid = esPid
                    cPidPreferred = isPreferred
                }
            default:
                break
            }

            pos = descEnd
        }

        snapshot.pmtPid = pid
        snapshot.serviceId = sid
        if let v = vPid { snapshot.videoPid = v }
        if let a = aPid { snapshot.audioPid = a }
        if let c = cPid { snapshot.captionPid = c }
    }

    private func parseSdt(_ b: [UInt8]) {
        guard b.count >= 15 else { return }
        var pos = 11
        let end = b.count - 4
        while pos + 5 <= end {
            let sid = (UInt16(b[pos]) << 8) | UInt16(b[pos + 1])
            let descLoopLen = (Int(b[pos + 3] & 0x0F) << 8) | Int(b[pos + 4])
            var d = pos + 5
            let dEnd = min(d + descLoopLen, end)
            while d + 2 <= dEnd {
                let tag = b[d]
                let len = Int(b[d + 1])
                if d + 2 + len > dEnd { break }
                if tag == 0x48 && len >= 3 { // Service descriptor
                    let provLen = Int(b[d + 3])
                    let provStart = d + 4
                    let nameLenPos = provStart + provLen
                    if nameLenPos < d + 2 + len {
                        let nameLen = Int(b[nameLenPos])
                        let nameStart = nameLenPos + 1
                        if nameStart + nameLen <= d + 2 + len {
                            let sName = AribTextDecoder.decode(Array(b[nameStart..<(nameStart + nameLen)]))
                            if !sName.isEmpty && (snapshot.serviceId == 0 || sid == snapshot.serviceId || snapshot.serviceName.isEmpty) {
                                snapshot.serviceName = sName
                                if snapshot.serviceId == 0 {
                                    snapshot.serviceId = sid
                                }
                            }
                        }
                    }
                }
                d += 2 + len
            }
            pos = dEnd
        }
    }

    private func parseEit(_ b: [UInt8], isSchedule: Bool) {
        guard b.count >= 18 else { return }
        let sid = (UInt16(b[3]) << 8) | UInt16(b[4])
        if snapshot.serviceId != 0 && sid != snapshot.serviceId {
            // Still accept if we don't have any program info yet
            if snapshot.presentProgram != nil && snapshot.schedulePrograms.isEmpty { return }
        }
        let secNum = b[6] // for 0x4E: 0 = present, 1 = following

        var pos = 14
        let end = b.count - 4
        while pos + 12 <= end {
            let eventId = (UInt16(b[pos]) << 8) | UInt16(b[pos + 1])
            let mjd = (Int(b[pos + 2]) << 8) | Int(b[pos + 3])
            let startH = bcd(b[pos + 4])
            let startM = bcd(b[pos + 5])
            let startS = bcd(b[pos + 6])
            let durH = bcd(b[pos + 7])
            let durM = bcd(b[pos + 8])
            let durS = bcd(b[pos + 9])
            let descLoopLen = (Int(b[pos + 10] & 0x0F) << 8) | Int(b[pos + 11])

            var title = ""
            var detail = ""
            var extParts: [String] = []
            var d = pos + 12
            let dEnd = min(d + descLoopLen, end)
            while d + 2 <= dEnd {
                let tag = b[d]
                let len = Int(b[d + 1])
                if d + 2 + len > dEnd { break }
                if tag == 0x4D && len >= 5 { // Short event descriptor
                    let nameLen = Int(b[d + 5])
                    let nStart = d + 6
                    if nStart + nameLen <= d + 2 + len {
                        title = AribTextDecoder.decode(Array(b[nStart..<(nStart + nameLen)]))
                        let txtLenPos = nStart + nameLen
                        if txtLenPos < d + 2 + len {
                            let txtLen = Int(b[txtLenPos])
                            let tStart = txtLenPos + 1
                            if tStart + txtLen <= d + 2 + len {
                                detail = AribTextDecoder.decode(Array(b[tStart..<(tStart + txtLen)]))
                            }
                        }
                    }
                } else if tag == 0x4E && len >= 6 { // Extended event descriptor
                    var e = d + 6
                    let eEnd = d + 2 + len
                    if e < eEnd {
                        let itemsLen = Int(b[e])
                        e += 1
                        let itemsEnd = min(e + itemsLen, eEnd)
                        while e + 2 <= itemsEnd {
                            let descLen = Int(b[e])
                            e += 1
                            var itemDesc = ""
                            if e + descLen <= itemsEnd {
                                itemDesc = AribTextDecoder.decode(Array(b[e..<(e + descLen)]))
                                e += descLen
                            }
                            guard e < itemsEnd else { break }
                            let itemTextLen = Int(b[e])
                            e += 1
                            if e + itemTextLen <= itemsEnd {
                                let itemText = AribTextDecoder.decode(Array(b[e..<(e + itemTextLen)]))
                                e += itemTextLen
                                if !itemDesc.isEmpty && !itemText.isEmpty {
                                    extParts.append("\(itemDesc): \(itemText)")
                                } else if !itemText.isEmpty {
                                    extParts.append(itemText)
                                }
                            }
                        }
                        if e < eEnd {
                            let textLen = Int(b[e])
                            e += 1
                            if e + textLen <= eEnd && textLen > 0 {
                                let extra = AribTextDecoder.decode(Array(b[e..<(e + textLen)]))
                                if !extra.isEmpty { extParts.append(extra) }
                            }
                        }
                    }
                }
                d += 2 + len
            }

            if !extParts.isEmpty {
                let joined = extParts.joined(separator: "\n")
                detail = detail.isEmpty ? joined : "\(detail)\n\(joined)"
            }

            let info = ProgramInfo(
                eventId: eventId,
                title: title,
                detail: detail,
                startTime: Self.parseMjdJst(mjd: mjd, h: startH, m: startM, s: startS),
                durationSeconds: durH * 3600 + durM * 60 + durS
            )

            if !title.isEmpty {
                if !isSchedule {
                    if secNum == 0 {
                        snapshot.presentProgram = info
                    } else if secNum == 1 {
                        snapshot.followingProgram = info
                    }
                }
                mergeScheduleProgram(info)
            }
            pos = dEnd
        }
    }

    private func mergeScheduleProgram(_ info: ProgramInfo) {
        if let idx = snapshot.schedulePrograms.firstIndex(where: { $0.eventId == info.eventId && info.eventId != 0 }) {
            var existing = snapshot.schedulePrograms[idx]
            if info.detail.count >= existing.detail.count {
                existing = info
            }
            snapshot.schedulePrograms[idx] = existing
        } else {
            snapshot.schedulePrograms.append(info)
        }
        snapshot.schedulePrograms.sort {
            ($0.startTime ?? .distantFuture) < ($1.startTime ?? .distantFuture)
        }
    }

    private func bcd(_ byte: UInt8) -> Int {
        Int((byte >> 4) & 0x0F) * 10 + Int(byte & 0x0F)
    }

    private static func parseMjdJst(mjd: Int, h: Int, m: Int, s: Int) -> Date? {
        guard mjd > 0 else { return nil }
        let yp = Int((Double(mjd) - 15078.2) / 365.25)
        let mp = Int((Double(mjd) - 14956.1 - Double(Int(Double(yp) * 365.25))) / 30.6001)
        let day = mjd - 14956 - Int(Double(yp) * 365.25) - Int(Double(mp) * 30.6001)
        let k = (mp == 14 || mp == 15) ? 1 : 0
        let year = 1900 + yp + k
        let month = mp - 1 - k * 12

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(identifier: "Asia/Tokyo")
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = h
        comps.minute = m
        comps.second = s
        return comps.date
    }

    private static func verifyCrc32(_ bytes: [UInt8]) -> Bool {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 {
                if (crc & 0x80000000) != 0 {
                    crc = (crc << 1) ^ 0x04C11DB7
                } else {
                    crc <<= 1
                }
            }
        }
        return crc == 0
    }
}
