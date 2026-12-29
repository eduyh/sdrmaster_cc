import SDRMasterCore
import SwiftUI

/// Renders proportional tick marks and frequency labels aligned with a macOS Slider's thumb travel.
struct FrequencyScaleBar: View {
    let ticks: [FrequencyScaleTick]
    let minHz: Double
    let maxHz: Double
    let unitSuffix: String
    var homeFreqHz: Double? = nil
    var onSelectFreq: ((UInt32) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = 8
            let usable = max(1, geo.size.width - inset * 2)
            let span = max(1, maxHz - minHz)
            let majorTicks = ticks.filter { $0.isMajor && $0.label != nil }

            ZStack(alignment: .topLeading) {
                // Baseline
                Rectangle()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: usable, height: 1)
                    .position(x: inset + usable / 2, y: 1)

                // Minor & major ticks
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                    let x = inset + CGFloat(tick.fraction) * usable
                    let tickH: CGFloat = tick.isMajor ? 7 : 4
                    Rectangle()
                        .fill(Color.secondary.opacity(tick.isMajor ? 0.75 : 0.35))
                        .frame(width: tick.isMajor ? 1.2 : 0.9, height: tickH)
                        .position(x: x, y: tickH / 2)
                }

                // Optional HOME / calling frequency marker
                if let homeHz = homeFreqHz, homeHz >= minHz, homeHz <= maxHz {
                    let frac = (homeHz - minHz) / span
                    let x = inset + CGFloat(frac) * usable
                    Rectangle()
                        .fill(Color.orange)
                        .frame(width: 2, height: 8.5)
                        .position(x: x, y: 4.25)
                        .help("HOME / 呼出周波数")
                }

                // Major labels
                ForEach(Array(majorTicks.enumerated()), id: \.offset) { idx, tick in
                    let rawX = inset + CGFloat(tick.fraction) * usable
                    let isLast = (idx == majorTicks.count - 1)
                    let baseLabel = tick.label ?? ""
                    let displayLabel = isLast && !unitSuffix.isEmpty ? "\(baseLabel) \(unitSuffix)" : baseLabel
                    let halfEstimate: CGFloat = isLast ? 26 : 16
                    let clampedX = min(max(rawX, inset + halfEstimate), geo.size.width - inset - halfEstimate)

                    Text(displayLabel)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .position(x: clampedX, y: 16.5)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let onSelectFreq {
                                onSelectFreq(UInt32(max(0, tick.freqHz).rounded()))
                            }
                        }
                }
            }
        }
        .frame(height: 24)
    }
}
