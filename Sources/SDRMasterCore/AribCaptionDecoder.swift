import Foundation

public struct CaptionMessage: Equatable, Sendable {
    public var lines: [String]
    public var styledLines: [AribTextDecoder.CaptionStyledLine]
    public var timestamp: Date

    public init(lines: [String], styledLines: [AribTextDecoder.CaptionStyledLine]? = nil, timestamp: Date = Date()) {
        self.lines = lines
        self.styledLines = styledLines ?? lines.map { AribTextDecoder.CaptionStyledLine(text: $0, colorIndex: 7) }
        self.timestamp = timestamp
    }

    public init(styledLines: [AribTextDecoder.CaptionStyledLine], timestamp: Date = Date()) {
        self.styledLines = styledLines
        self.lines = styledLines.map { $0.text }
        self.timestamp = timestamp
    }
}

/// ARIB STD-B24 C-profile (1seg) closed caption decoder.
/// Parses Independent PES packets (`data_identifier == 0x80`) carried on PID discovered in PMT.
public final class AribCaptionDecoder {
    public var onCaption: ((CaptionMessage?) -> Void)?

    private var scheduledWorkItems: [DispatchWorkItem] = []
    private var clearWorkItem: DispatchWorkItem?
    private var activeLines: [AribTextDecoder.CaptionStyledLine] = []
    private var primaryTcs: UInt8 = 0 // 0 = ARIB 8-bit JIS, 1 = UCS/UTF-8
    private let queue = DispatchQueue(label: "com.sdrmaster.caption")

    public init() {}

    public func reset() {
        queue.async { [weak self] in
            guard let self else { return }
            self.cancelTimers()
            self.activeLines.removeAll()
            self.primaryTcs = 0
            self.onCaption?(nil)
        }
    }

    private func cancelTimers() {
        for item in scheduledWorkItems {
            item.cancel()
        }
        scheduledWorkItems.removeAll()
        clearWorkItem?.cancel()
        clearWorkItem = nil
    }

    public func feedPesPacket(_ pes: Data) {
        let b = [UInt8](pes)
        // Minimum PES header: 00 00 01 BD len(2) flags(2) hdr_len(1)
        guard b.count >= 12, b[0] == 0x00, b[1] == 0x00, b[2] == 0x01 else { return }
        let hdrLen = Int(b[8])
        var pos = 9 + hdrLen
        guard pos + 3 <= b.count else { return }

        // Independent PES header: data_identifier == 0x80 (caption)
        let dataId = b[pos]
        guard dataId == 0x80 else { return }
        let pesDataHeaderLen = Int(b[pos + 2] & 0x0F)
        pos += 3 + pesDataHeaderLen
        guard pos + 5 <= b.count else { return }

        // ARIB STD-B24 Table 9-1:
        // Upper 6 bits = data_group_id (0x00/0x20 management; 0x01..0x08/0x21..0x28 languages 1..8)
        // Lower 2 bits = data_group_version
        let dataGroupId = (b[pos] >> 2) & 0x3F
        let dgType = dataGroupId & 0x1F
        let dataGroupSize = (Int(b[pos + 3]) << 8) | Int(b[pos + 4])
        pos += 5
        guard pos + dataGroupSize <= b.count else { return }

        var p = pos
        let end = pos + dataGroupSize
        guard p + 1 <= end else { return }

        let tmd = (b[p] >> 6) & 0x03
        p += 1

        // Management data (dgType == 0): read TCS for language 1
        if dgType == 0 {
            if tmd == 2 { p += 5 } // OTM
            guard p + 1 <= end else { return }
            let numLang = Int(b[p])
            p += 1
            if numLang >= 1 && p + 6 <= end {
                // language_tag(3) + reserved(1) + DMF(4) = 1 byte
                // if DMF == 12/13/14 (+1 byte DC)
                let dmf = b[p] & 0x0F
                p += 1
                if dmf == 0x0C || dmf == 0x0D || dmf == 0x0E {
                    p += 1
                }
                guard p + 4 <= end else { return }
                p += 3 // ISO_639_language_code
                let fmtByte = b[p]
                // format(4) + TCS(2) + rollup_mode(2)
                let tcs = (fmtByte >> 2) & 0x03
                queue.async { [weak self] in
                    self?.primaryTcs = tcs
                }
            }
            return
        }

        // Only parse 1st language (Japanese) caption statement data
        guard dgType == 1 else { return }

        if tmd == 1 || tmd == 2 {
            // Skip STM (5 bytes: 36-bit time + 4 reserved)
            p += 5
        }
        guard p + 3 <= end else { return }

        let dataUnitLoopLen = (Int(b[p]) << 16) | (Int(b[p + 1]) << 8) | Int(b[p + 2])
        p += 3
        let loopEnd = min(p + dataUnitLoopLen, end)

        var rawUnits: [[UInt8]] = []
        while p + 5 <= loopEnd {
            let unitSeparator = b[p]
            let unitParam = b[p + 1]
            let unitSize = (Int(b[p + 2]) << 16) | (Int(b[p + 3]) << 8) | Int(b[p + 4])
            p += 5
            guard unitSeparator == 0x1F, p + unitSize <= loopEnd else { break }

            if unitParam == 0x20 { // Statement body
                rawUnits.append(Array(b[p..<(p + unitSize)]))
            }
            p += unitSize
        }

        guard !rawUnits.isEmpty else { return }

        queue.async { [weak self] in
            guard let self else { return }
            var allSteps: [AribTextDecoder.CaptionStep] = []
            for slice in rawUnits {
                if self.primaryTcs == 1 {
                    if let s = String(bytes: slice, encoding: .utf8) {
                        let lines = s.components(separatedBy: "\n")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                            .map { AribTextDecoder.CaptionStyledLine(text: $0, colorIndex: 7) }
                        if !lines.isEmpty {
                            allSteps.append(AribTextDecoder.CaptionStep(delayBeforeSeconds: 0, clearScreen: true, lines: lines))
                        }
                    }
                } else {
                    allSteps.append(contentsOf: AribTextDecoder.decodeCaptionSteps(slice, defaultGrIsKanji: true))
                }
            }

            guard !allSteps.isEmpty else { return }

            if allSteps[0].clearScreen {
                self.cancelTimers()
            } else {
                self.clearWorkItem?.cancel()
                self.clearWorkItem = nil
            }

            var cumulativeDelay: Double = 0
            var lastVisibleDelay: Double = 0
            var hasVisible = false
            var endsWithClear = false

            for step in allSteps {
                cumulativeDelay += step.delayBeforeSeconds
                let applyBlock: () -> Void = { [weak self] in
                    guard let self else { return }
                    if step.clearScreen && step.lines.isEmpty {
                        self.activeLines.removeAll()
                        self.onCaption?(nil)
                    } else if step.clearScreen && !step.lines.isEmpty {
                        self.activeLines = Array(step.lines.suffix(3))
                        self.onCaption?(CaptionMessage(styledLines: self.activeLines))
                    } else if !step.lines.isEmpty {
                        self.activeLines.append(contentsOf: step.lines)
                        if self.activeLines.count > 3 {
                            self.activeLines = Array(self.activeLines.suffix(3))
                        }
                        self.onCaption?(CaptionMessage(styledLines: self.activeLines))
                    }
                }

                if cumulativeDelay <= 0.001 {
                    applyBlock()
                } else {
                    let item = DispatchWorkItem(block: applyBlock)
                    self.scheduledWorkItems.append(item)
                    self.queue.asyncAfter(deadline: .now() + cumulativeDelay, execute: item)
                }

                if !step.lines.isEmpty {
                    hasVisible = true
                    lastVisibleDelay = cumulativeDelay
                    endsWithClear = false
                } else if step.clearScreen {
                    endsWithClear = true
                }
            }

            if hasVisible && !endsWithClear {
                let clearItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.activeLines.removeAll()
                    self.onCaption?(nil)
                }
                self.clearWorkItem = clearItem
                self.queue.asyncAfter(deadline: .now() + lastVisibleDelay + 10.0, execute: clearItem)
            }
        }
    }
}
