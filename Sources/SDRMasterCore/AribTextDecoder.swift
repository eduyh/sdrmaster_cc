import Foundation

/// ARIB STD-B24 8-bit JIS character decoder to UTF-8.
/// Supports Kanji (JIS X 0208 via EUC-JP), Hiragana, Katakana, Alphanumeric,
/// JIS X 0201 half-width Katakana, and common ARIB additional symbols (e.g. [字], [二], [デ], [新]).
public final class AribTextDecoder {

    private enum CharSet {
        case kanji          // 2-byte JIS X 0208 / ARIB symbols (0x42 / 0x39 / 0x3B)
        case alphanumeric   // 1-byte (0x4A)
        case hiragana       // 1-byte (0x30)
        case katakana       // 1-byte (0x31)
        case jisKana        // 1-byte half-width katakana (0x49)
        case mosaic         // ignored / space
        case drcs           // skipped
        case additionalSym  // 2-byte ARIB STD-B24 additional symbols (0x3B)
    }

    private enum BufferSlot {
        case g0, g1, g2, g3
    }

    private static let hiraganaTable: [UInt8: String] = {
        let chars = Array("　ぁあぃいぅうぇえぉおかがきぎくぐけげこごさざしじすずせぜそぞただちぢっつづてでとどなにぬねのはばぱひびぴふぶぷへべぺほぼぽまみむめもゃやゅゆょよらりるれろゎわゐゑをん")
        var dict: [UInt8: String] = [:]
        // ARIB 0x30 Hiragana maps 0x21..0x73
        for (i, ch) in chars.enumerated() where i > 0 {
            let code = UInt8(0x20 + i)
            if code <= 0x7E {
                dict[code] = String(ch)
            }
        }
        dict[0x77] = "ゝ"
        dict[0x78] = "ゞ"
        dict[0x79] = "ー"
        dict[0x7A] = "。"
        dict[0x7B] = "「"
        dict[0x7C] = "」"
        dict[0x7D] = "、"
        dict[0x7E] = "・"
        return dict
    }()

    private static let katakanaTable: [UInt8: String] = {
        let chars = Array("　ァアィイゥウェエォオカガキギクグケゲコゴサザシジスズセゼソゾタダチヂッツヅテデトドナニヌネノハバパヒビピフブプヘベペホボポマミムメモャヤュユョヨラリルレロヮワヰヱヲンヴヵヶ")
        var dict: [UInt8: String] = [:]
        for (i, ch) in chars.enumerated() where i > 0 {
            let code = UInt8(0x20 + i)
            if code <= 0x7E {
                dict[code] = String(ch)
            }
        }
        dict[0x77] = "ヽ"
        dict[0x78] = "ヾ"
        dict[0x79] = "ー"
        dict[0x7A] = "。"
        dict[0x7B] = "「"
        dict[0x7C] = "」"
        dict[0x7D] = "、"
        dict[0x7E] = "・"
        return dict
    }()

    private static let jisHalfKanaTable: [UInt8: String] = {
        let chars = Array("。「」、・ヲァィゥェォャュョッーアイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワン゛゜")
        var dict: [UInt8: String] = [:]
        for (i, ch) in chars.enumerated() {
            let code = UInt8(0x21 + i)
            if code <= 0x5F {
                dict[code] = String(ch)
            }
        }
        return dict
    }()

    // Common ARIB STD-B24 broadcast symbols (row 0x7A / 0x7C in 2-byte Kanji space)
    private static let aribSymbols: [UInt16: String] = [
        // Row 0x7A (ARIB STD-B24 Table 7-10)
        0x7A50: "[HV]", 0x7A51: "[SD]", 0x7A52: "[P]", 0x7A53: "[W]",
        0x7A54: "[MV]", 0x7A55: "[手]", 0x7A56: "[字]", 0x7A57: "[双]",
        0x7A58: "[デ]", 0x7A59: "[S]", 0x7A5A: "[二]", 0x7A5B: "[多]",
        0x7A5C: "[解]", 0x7A5D: "[SS]", 0x7A5E: "[B]", 0x7A5F: "[N]",
        0x7A60: "■", 0x7A61: "●", 0x7A62: "[天]", 0x7A63: "[交]",
        0x7A64: "[映]", 0x7A65: "[無]", 0x7A66: "[料]", 0x7A67: "[前]",
        0x7A68: "[後]", 0x7A69: "[再]", 0x7A6A: "[新]", 0x7A6B: "[初]",
        0x7A6C: "[終]", 0x7A6D: "[生]", 0x7A6E: "[販]", 0x7A6F: "[声]",
        0x7A70: "[吹]", 0x7A71: "[PPV]", 0x7A72: "(秘)", 0x7A73: "ほか",
        // Row 0x7C (Common extra symbols)
        0x7C21: "→", 0x7C22: "←", 0x7C23: "↑", 0x7C24: "↓",
        0x7C25: "●", 0x7C26: "○", 0x7C27: "年", 0x7C28: "月",
        0x7C29: "日", 0x7C2A: "円", 0x7C2B: "㎡", 0x7C2C: "㎥",
        0x7C2D: "㎝", 0x7C2E: "㎠", 0x7C2F: "㎤", 0x7C30: "0.",
        0x7C31: "1.", 0x7C32: "2.", 0x7C33: "3.", 0x7C34: "4.",
        0x7C35: "5.", 0x7C36: "6.", 0x7C37: "7.", 0x7C38: "8.",
        0x7C39: "9.", 0x7C3A: "氏", 0x7C3B: "副", 0x7C3C: "元",
        0x7C3D: "故", 0x7C3E: "名", 0x7C3F: "新", 0x7C40: "古",
        0x7C41: "中", 0x7C42: "小", 0x7C43: "大", 0x7C44: "特",
        0x7C45: "監", 0x7C46: "企", 0x7C47: "協", 0x7C48: "賛",
        0x7C49: "追", 0x7C4A: "発", 0x7C4B: "全", 0x7C4C: "有",
        0x7C4D: "代", 0x7C4E: "明", 0x7C4F: "休", 0x7C50: "写",
        0x7C51: "再", 0x7C52: "同", 0x7C53: "事", 0x7C54: "秘",
        0x7C55: "正", 0x7C56: "上", 0x7C57: "下", 0x7C58: "左",
        0x7C59: "右", 0x7C5A: "医", 0x7C5B: "宗", 0x7C5C: "学",
        0x7C5D: "監", 0x7C5E: "企", 0x7C5F: "協",
        // Row 0x7D (Enclosed numbers / symbols)
        0x7D21: "①", 0x7D22: "②", 0x7D23: "③", 0x7D24: "④",
        0x7D25: "⑤", 0x7D26: "⑥", 0x7D27: "⑦", 0x7D28: "⑧",
        0x7D29: "⑨", 0x7D2A: "⑩", 0x7D2B: "⑪", 0x7D2C: "⑫",
        0x7D2D: "⑬", 0x7D2E: "⑭", 0x7D2F: "⑮", 0x7D30: "⑯",
        0x7D31: "⑰", 0x7D32: "⑱", 0x7D33: "⑲", 0x7D34: "⑳",
        0x7D50: "【", 0x7D51: "】",
    ]

    public struct CaptionStyledLine: Equatable, Sendable {
        public var text: String
        public var colorIndex: Int // 0..7 ARIB standard color (7 = white default)

        public init(text: String, colorIndex: Int = 7) {
            self.text = text
            self.colorIndex = colorIndex
        }
    }

    public struct CaptionStep: Equatable, Sendable {
        public var delayBeforeSeconds: Double
        public var clearScreen: Bool
        public var lines: [CaptionStyledLine]

        public init(delayBeforeSeconds: Double = 0, clearScreen: Bool = false, lines: [CaptionStyledLine] = []) {
            self.delayBeforeSeconds = delayBeforeSeconds
            self.clearScreen = clearScreen
            self.lines = lines
        }
    }

    public struct CaptionResult {
        public var text: String
        public var clearScreen: Bool
        public var colorIndex: Int? // 0..7 ARIB standard color
    }

    public init() {}

    /// Decode an ARIB STD-B24 8-bit string (SDT/EIT text) to UTF-8.
    public static func decode(_ bytes: [UInt8]) -> String {
        return decodeWithControl(bytes).text
    }

    public static func decode(_ data: Data) -> String {
        return decode([UInt8](data))
    }

    /// Compatibility wrapper returning combined text and flags from the first visible step.
    public static func decodeWithControl(_ bytes: [UInt8]) -> CaptionResult {
        // SDT/EIT default state: GL=G0 (Kanji), GR=G2 (Hiragana)
        let steps = decodeCaptionSteps(bytes, defaultGrIsKanji: false)
        let hadClear = steps.contains { $0.clearScreen }
        let allLines = steps.flatMap { $0.lines }
        let text = allLines.map { $0.text }.joined(separator: "\n")
        return CaptionResult(
            text: text.trimmingCharacters(in: .whitespaces),
            clearScreen: hadClear && allLines.isEmpty,
            colorIndex: allLines.last?.colorIndex
        )
    }

    /// Decode an ARIB STD-B24 caption statement body into timed display steps with per-line foreground colors.
    /// For 1seg C-profile captions (`defaultGrIsKanji: true`), `GR` defaults to `G0` (2-byte Kanji/EUC-JP)
    /// as transmitted by Japanese broadcasters; for SDT/EIT metadata pass `false` (`GR = G2` Hiragana).
    public static func decodeCaptionSteps(_ bytes: [UInt8], defaultGrIsKanji: Bool = true) -> [CaptionStep] {
        // Default ARIB STD-B24 sets: G0=Kanji, G1=Alphanumeric, G2=Hiragana, G3=Katakana
        var g: [CharSet] = [.kanji, .alphanumeric, .hiragana, .katakana]
        var gl = 0
        var gr = defaultGrIsKanji ? 0 : 2
        var singleShift: Int? = nil

        var steps: [CaptionStep] = []
        var stepDelay: Double = 0
        var stepClear = false
        var stepLines: [CaptionStyledLine] = []
        var curLine = ""
        var curColor = 7 // ARIB white default
        var lineColor = 7
        var lastApsRow: UInt8? = nil
        var pendingDelayAfterStep = false

        var i = 0
        let count = bytes.count

        func commitCurrentLine() {
            let trimmed = curLine.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                stepLines.append(CaptionStyledLine(text: trimmed, colorIndex: lineColor))
            }
            curLine.removeAll(keepingCapacity: true)
            lineColor = curColor
        }

        func flushStep(nextDelay: Double, nextClear: Bool) {
            commitCurrentLine()
            if stepClear || !stepLines.isEmpty {
                steps.append(CaptionStep(delayBeforeSeconds: stepDelay, clearScreen: stepClear, lines: stepLines))
            }
            stepDelay = nextDelay
            stepClear = nextClear
            stepLines.removeAll(keepingCapacity: true)
            pendingDelayAfterStep = false
        }

        func setCharSet(slot: Int, cs: CharSet) {
            if slot >= 0 && slot < 4 {
                g[slot] = cs
            }
        }

        func charSetFromFinal(_ f: UInt8) -> CharSet {
            switch f {
            case 0x42, 0x39, 0x3A: return .kanji
            case 0x3B: return .additionalSym
            case 0x4A, 0x36: return .alphanumeric
            case 0x30: return .hiragana
            case 0x31: return .katakana
            case 0x49, 0x32: return .jisKana
            case 0x33, 0x34, 0x35: return .mosaic
            case 0x40, 0x41, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
                 0x4B, 0x4C, 0x4D, 0x4E, 0x4F: return .drcs
            default: return .alphanumeric
            }
        }

        while i < count {
            let b = bytes[i]

            // C0 control codes
            if b <= 0x20 {
                switch b {
                case 0x08: // APB (Active Position Backward)
                    break
                case 0x09: // APF (Active Position Forward)
                    if !curLine.isEmpty && !curLine.hasSuffix(" ") {
                        curLine.append(" ")
                    }
                case 0x0A, 0x0D: // APD / APR (newline)
                    commitCurrentLine()
                case 0x0B: // APU (Active Position Up)
                    break
                case 0x0C: // CS (Clear Screen)
                    if pendingDelayAfterStep || !stepLines.isEmpty || !curLine.isEmpty {
                        flushStep(nextDelay: stepDelay, nextClear: true)
                    } else {
                        stepClear = true
                    }
                    lastApsRow = nil
                case 0x0E: // LS1 (SO) -> GL = G1
                    gl = 1
                case 0x0F: // LS0 (SI) -> GL = G0
                    gl = 0
                case 0x16: // PAPF (1 param byte)
                    i += 2
                    continue
                case 0x19: // SS2
                    singleShift = 2
                case 0x1C: // APS (Active Position Set: 2 param bytes P1=row, P2=col)
                    if i + 2 < count {
                        let row = bytes[i + 1]
                        if let prev = lastApsRow, prev != row, !curLine.isEmpty {
                            commitCurrentLine()
                        } else if lastApsRow == nil && !curLine.isEmpty {
                            commitCurrentLine()
                        }
                        lastApsRow = row
                    }
                    i += 3
                    continue
                case 0x1D: // SS3
                    singleShift = 3
                case 0x1B: // ESC sequence
                    if i + 1 < count {
                        let e1 = bytes[i + 1]
                        if e1 == 0x6E { gl = 2; i += 2; continue } // LS2
                        if e1 == 0x6F { gl = 3; i += 2; continue } // LS3
                        if e1 == 0x7E { gr = 1; i += 2; continue } // LS1R
                        if e1 == 0x7D { gr = 2; i += 2; continue } // LS2R
                        if e1 == 0x7C { gr = 3; i += 2; continue } // LS3R

                        // 2-byte G-set designation: ESC $ (F) or ESC $ (x) (F)
                        if e1 == 0x24 && i + 2 < count {
                            let e2 = bytes[i + 2]
                            if e2 >= 0x28 && e2 <= 0x2B {
                                let slot = Int(e2 - 0x28)
                                if i + 3 < count {
                                    let e3 = bytes[i + 3]
                                    if e3 == 0x20 && i + 4 < count {
                                        setCharSet(slot: slot, cs: .drcs)
                                        i += 5
                                        continue
                                    } else {
                                        setCharSet(slot: slot, cs: charSetFromFinal(e3))
                                        i += 4
                                        continue
                                    }
                                }
                            } else {
                                setCharSet(slot: 0, cs: charSetFromFinal(e2))
                                i += 3
                                continue
                            }
                        }

                        // 1-byte G-set designation: ESC (/)/*/+ F
                        if e1 >= 0x28 && e1 <= 0x2B && i + 2 < count {
                            let slot = Int(e1 - 0x28)
                            let e2 = bytes[i + 2]
                            if e2 == 0x20 && i + 3 < count {
                                setCharSet(slot: slot, cs: .drcs)
                                i += 4
                                continue
                            } else {
                                setCharSet(slot: slot, cs: charSetFromFinal(e2))
                                i += 3
                                continue
                            }
                        }
                    }
                    i += 1
                    continue
                case 0x20:
                    curLine.append(" ")
                default:
                    break
                }
                i += 1
                continue
            }

            // C1 control codes (0x80..0x9F)
            if b >= 0x80 && b <= 0x9F {
                switch b {
                case 0x80...0x87: // Foreground colors BKF..WHF (0..7)
                    let newColor = Int(b - 0x80)
                    if curLine.isEmpty {
                        lineColor = newColor
                    }
                    curColor = newColor
                case 0x89, 0x8A, 0x8B, 0x8C, 0x8D, 0x8E, 0x8F:
                    break // character size / normal / small / medium / etc.
                case 0x90: // COL (0x90 0x20 P2 or 0x90 P1)
                    if i + 1 < count && bytes[i + 1] == 0x20 {
                        i += 3
                    } else {
                        if i + 1 < count {
                            let p1 = bytes[i + 1]
                            if p1 >= 0x40 && p1 <= 0x47 {
                                let newColor = Int(p1 - 0x40)
                                if curLine.isEmpty { lineColor = newColor }
                                curColor = newColor
                            }
                        }
                        i += 2
                    }
                    continue
                case 0x91: // FLC (1 param)
                    i += 2; continue
                case 0x92: // CDC (0x92 0x20 P2 or 0x92 P1)
                    if i + 1 < count && bytes[i + 1] == 0x20 {
                        i += 3
                    } else {
                        i += 2
                    }
                    continue
                case 0x93: // POL (1 param)
                    i += 2; continue
                case 0x94: // WMM (1 param)
                    i += 2; continue
                case 0x95: // MACRO (1 param)
                    i += 2; continue
                case 0x97: // HLC (1 param)
                    i += 2; continue
                case 0x98: // RPC (1 param)
                    i += 2; continue
                case 0x9B: // CSI: skip until final byte (0x40..0x7E)
                    i += 1
                    while i < count {
                        let c = bytes[i]
                        i += 1
                        if c >= 0x40 && c <= 0x7E { break }
                    }
                    continue
                case 0x9D: // TIME
                    if i + 2 < count && bytes[i + 1] == 0x20 {
                        let waitSec = Double(bytes[i + 2] & 0x3F) * 0.1
                        if waitSec > 0 {
                            flushStep(nextDelay: waitSec, nextClear: false)
                            pendingDelayAfterStep = true
                        }
                        i += 3
                    } else if i + 1 < count && bytes[i + 1] == 0x28 {
                        i += 3
                    } else {
                        i += 2
                    }
                    continue
                default:
                    break
                }
                i += 1
                continue
            }

            if b == 0x7F || b == 0xA0 || b == 0xFF {
                curLine.append(" ")
                i += 1
                continue
            }

            let isGR = b >= 0xA1
            let activeSlot: Int
            if let ss = singleShift {
                activeSlot = ss
                singleShift = nil
            } else {
                activeSlot = isGR ? gr : gl
            }
            let cs = g[activeSlot]
            let code = b & 0x7F

            switch cs {
            case .kanji, .additionalSym:
                if i + 1 < count {
                    let b2 = bytes[i + 1] & 0x7F
                    i += 2
                    let pair = (UInt16(code) << 8) | UInt16(b2)
                    if let sym = aribSymbols[pair] {
                        curLine.append(sym)
                    } else if cs == .kanji && code >= 0x21 && code <= 0x74 && b2 >= 0x21 && b2 <= 0x7E {
                        let euc: [UInt8] = [code | 0x80, b2 | 0x80]
                        if let s = String(bytes: euc, encoding: .japaneseEUC) {
                            curLine.append(s)
                        }
                    } else if let s = String(bytes: [code | 0x80, b2 | 0x80], encoding: .japaneseEUC) {
                        curLine.append(s)
                    }
                } else {
                    i += 1
                }
            case .hiragana:
                if let s = hiraganaTable[code] {
                    curLine.append(s)
                }
                i += 1
            case .katakana:
                if let s = katakanaTable[code] {
                    curLine.append(s)
                }
                i += 1
            case .jisKana:
                if let s = jisHalfKanaTable[code] {
                    curLine.append(s)
                }
                i += 1
            case .alphanumeric:
                if code >= 0x21 && code <= 0x7E {
                    curLine.append(Character(UnicodeScalar(code)))
                }
                i += 1
            case .drcs, .mosaic:
                curLine.append("・")
                i += 1
            }
        }

        flushStep(nextDelay: 0, nextClear: false)
        return steps
    }
}
