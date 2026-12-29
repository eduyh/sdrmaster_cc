import Foundation

public enum FrequencyScaleUnit: Sendable {
    case khz
    case mhz
}

public struct FrequencyScaleTick: Equatable, Sendable {
    public let freqHz: Double
    public let fraction: Double
    public let label: String?
    public let isMajor: Bool

    public init(freqHz: Double, fraction: Double, label: String?, isMajor: Bool) {
        self.freqHz = freqHz
        self.fraction = fraction
        self.label = label
        self.isMajor = isMajor
    }
}

/// Generates clean major/minor tick marks and formatted frequency labels for tuning sliders.
public enum FrequencyScaleGenerator {
    public static func radioTicks(for band: RadioBand) -> [FrequencyScaleTick] {
        let minHz = Double(band.minFreqHz)
        let maxHz = Double(band.maxFreqHz)
        let span = max(1.0, maxHz - minHz)
        var ticks: [FrequencyScaleTick] = []

        switch band {
        case .fm:
            // 76–96 MHz: major every 4 MHz, minor every 1 MHz
            for mhz in 76...96 {
                let hz = Double(mhz) * 1_000_000.0
                let isMajor = (mhz - 76) % 4 == 0
                ticks.append(FrequencyScaleTick(
                    freqHz: hz,
                    fraction: (hz - minHz) / span,
                    label: isMajor ? "\(mhz)" : nil,
                    isMajor: isMajor
                ))
            }
        case .am:
            // 522–1701 kHz: clean kHz major markers + minor ticks every 50 kHz
            let majors: [Double] = [522_000, 750_000, 1_000_000, 1_250_000, 1_500_000, 1_701_000]
            for khz in stride(from: 550, through: 1650, by: 50) {
                let hz = Double(khz) * 1_000.0
                if majors.contains(where: { abs($0 - hz) < 25_000 }) { continue }
                ticks.append(FrequencyScaleTick(
                    freqHz: hz,
                    fraction: (hz - minHz) / span,
                    label: nil,
                    isMajor: false
                ))
            }
            for hz in majors {
                ticks.append(FrequencyScaleTick(
                    freqHz: hz,
                    fraction: (hz - minHz) / span,
                    label: "\(Int((hz / 1_000.0).rounded()))",
                    isMajor: true
                ))
            }
        case .sw:
            // 2.3–26.1 MHz: major markers + minor ticks every 1 MHz
            let majors: [(Double, String)] = [
                (2_300_000, "2.3"),
                (6_000_000, "6"),
                (10_000_000, "10"),
                (14_000_000, "14"),
                (18_000_000, "18"),
                (22_000_000, "22"),
                (26_100_000, "26.1"),
            ]
            for mhz in 3...25 {
                let hz = Double(mhz) * 1_000_000.0
                if majors.contains(where: { abs($0.0 - hz) < 400_000 }) { continue }
                ticks.append(FrequencyScaleTick(
                    freqHz: hz,
                    fraction: (hz - minHz) / span,
                    label: nil,
                    isMajor: false
                ))
            }
            for (hz, lbl) in majors {
                ticks.append(FrequencyScaleTick(
                    freqHz: hz,
                    fraction: (hz - minHz) / span,
                    label: lbl,
                    isMajor: true
                ))
            }
        }

        return ticks.sorted { $0.freqHz < $1.freqHz }
    }

    public static func bandTicks(
        minHz: Double,
        maxHz: Double,
        unit: FrequencyScaleUnit = .mhz
    ) -> [FrequencyScaleTick] {
        guard maxHz > minHz else { return [] }
        let span = maxHz - minHz

        let candidates: [Double] = [
            1_000, 2_000, 5_000,
            10_000, 20_000, 25_000, 50_000,
            100_000, 200_000, 250_000, 500_000,
            1_000_000, 2_000_000, 5_000_000, 10_000_000,
        ]

        // Choose a major step giving ~4–6 major ticks (strictly preferring count in 3...7).
        var majorStep = candidates.last!
        var bestScore = Double.greatestFiniteMagnitude
        for step in candidates {
            let count = span / step
            if count >= 2.5 && count <= 7.5 {
                let score = abs(count - 5.0)
                if score < bestScore {
                    bestScore = score
                    majorStep = step
                }
            }
        }
        if bestScore == .greatestFiniteMagnitude {
            majorStep = candidates.min(by: { abs(span / $0 - 5.0) < abs(span / $1 - 5.0) }) ?? (span / 4.0)
        }

        let minorStep: Double
        let ratioCheck5 = (majorStep / 5.0)
        if ratioCheck5 >= 1_000 && abs(ratioCheck5 - (ratioCheck5 / 1_000).rounded() * 1_000) < 1e-3 {
            minorStep = majorStep / 5.0
        } else if (majorStep / 4.0) >= 500 {
            minorStep = majorStep / 4.0
        } else {
            minorStep = majorStep / 2.0
        }

        var majorFreqs: [Double] = []
        let firstMajor = (minHz / majorStep).rounded(.up) * majorStep
        var cur = firstMajor
        while cur <= maxHz + 1e-3 {
            let clamped = min(max(cur, minHz), maxHz)
            if majorFreqs.last.map({ abs(clamped - $0) > 1.0 }) ?? true {
                majorFreqs.append(clamped)
            }
            cur += majorStep
        }

        // Ensure edge labels exist when no aligned major tick is close to an edge.
        let edgeThreshold = 0.09 * span
        if majorFreqs.first.map({ $0 - minHz > edgeThreshold }) ?? true {
            majorFreqs.insert(minHz, at: 0)
        }
        if majorFreqs.last.map({ maxHz - $0 > edgeThreshold }) ?? true {
            majorFreqs.append(maxHz)
        }

        let decimals = labelDecimals(for: majorFreqs, unit: unit)
        var ticks: [FrequencyScaleTick] = []

        for hz in majorFreqs {
            let frac = max(0.0, min(1.0, (hz - minHz) / span))
            ticks.append(FrequencyScaleTick(
                freqHz: hz,
                fraction: frac,
                label: formatLabel(hz: hz, unit: unit, decimals: decimals),
                isMajor: true
            ))
        }

        let firstMinor = (minHz / minorStep).rounded(.up) * minorStep
        var m = firstMinor
        let majorExclusion = minorStep * 0.25
        while m <= maxHz + 1e-3 {
            if !majorFreqs.contains(where: { abs($0 - m) < majorExclusion }) {
                let frac = max(0.0, min(1.0, (m - minHz) / span))
                ticks.append(FrequencyScaleTick(
                    freqHz: m,
                    fraction: frac,
                    label: nil,
                    isMajor: false
                ))
            }
            m += minorStep
        }

        return ticks.sorted { $0.freqHz < $1.freqHz }
    }

    private static func labelDecimals(for freqs: [Double], unit: FrequencyScaleUnit) -> Int {
        switch unit {
        case .khz:
            let allInt = freqs.allSatisfy { abs(($0 / 1_000.0) - ($0 / 1_000.0).rounded()) < 1e-3 }
            return allInt ? 0 : 1
        case .mhz:
            if freqs.allSatisfy({ abs(($0 / 1_000_000.0) - ($0 / 1_000_000.0).rounded()) < 1e-4 }) {
                return 0
            }
            if freqs.allSatisfy({ abs(($0 / 100_000.0) - ($0 / 100_000.0).rounded()) < 1e-3 }) {
                return 1
            }
            if freqs.allSatisfy({ abs(($0 / 10_000.0) - ($0 / 10_000.0).rounded()) < 1e-3 }) {
                return 2
            }
            return 3
        }
    }

    private static func formatLabel(hz: Double, unit: FrequencyScaleUnit, decimals: Int) -> String {
        switch unit {
        case .khz:
            return String(format: "%.\(decimals)f", hz / 1_000.0)
        case .mhz:
            return String(format: "%.\(decimals)f", hz / 1_000_000.0)
        }
    }
}
