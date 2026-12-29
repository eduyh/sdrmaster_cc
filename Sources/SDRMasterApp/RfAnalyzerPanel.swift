import CoreGraphics
import QuartzCore
import SDRMasterCore
import SwiftUI

private final class RfAnalyzerState: ObservableObject {
    @Published var x: CGFloat? = nil

    static let barCount = 256
    var peakBars: [Float] = []
    private var lastUpdateTime: CFTimeInterval = 0
    private var lastCenterHz: UInt32 = 0
    private var lastSpanHz: Float = 0

    func aggregatedBars(from bins: [Float], count: Int = barCount) -> [Float] {
        guard !bins.isEmpty, count > 0 else { return [] }
        var out = [Float](repeating: -90.0, count: count)
        let n = bins.count
        for i in 0..<count {
            let start = i * n / count
            let end = max(start + 1, (i + 1) * n / count)
            var mx: Float = -90.0
            for j in start..<min(end, n) {
                if bins[j] > mx { mx = bins[j] }
            }
            out[i] = mx
        }
        return out
    }

    func updatePeaks(bins: [Float], centerHz: UInt32, spanHz: Float) {
        let bars = aggregatedBars(from: bins, count: Self.barCount)
        guard !bars.isEmpty else {
            peakBars = []
            return
        }
        let now = CACurrentMediaTime()
        let allFloor = bars.allSatisfy { $0 <= -89.5 }
        if peakBars.count != bars.count || centerHz != lastCenterHz || spanHz != lastSpanHz || allFloor {
            peakBars = bars
        } else {
            let dt = min(0.5, max(0.01, now - lastUpdateTime))
            let decay = Float(dt * 6.0) // 6 dB/sec smooth falloff
            for i in 0..<bars.count {
                peakBars[i] = max(bars[i], peakBars[i] - decay)
            }
        }
        lastUpdateTime = now
        lastCenterHz = centerHz
        lastSpanHz = spanHz
    }
}

struct RfStackedAnalyzerView: View {
    let displayMode: RfDisplayMode
    let bins: [Float]
    let waterfallImage: CGImage?
    let displayCenterHz: UInt32
    let tunedFreqHz: UInt32
    let spanHz: Float
    let onClickFrequency: ((UInt32) -> Void)?

    @StateObject private var state = RfAnalyzerState()

    init(
        displayMode: RfDisplayMode,
        bins: [Float],
        waterfallImage: CGImage?,
        displayCenterHz: UInt32,
        tunedFreqHz: UInt32,
        spanHz: Float,
        onClickFrequency: ((UInt32) -> Void)? = nil
    ) {
        self.displayMode = displayMode
        self.bins = bins
        self.waterfallImage = waterfallImage
        self.displayCenterHz = displayCenterHz
        self.tunedFreqHz = tunedFreqHz
        self.spanHz = spanHz
        self.onClickFrequency = onClickFrequency
    }

    private func formatFreq(_ hz: UInt32) -> String {
        if hz < 1_000_000 {
            return String(format: "%.1f kHz", Double(hz) / 1_000.0)
        }
        return String(format: "%.4f MHz", Double(hz) / 1_000_000.0)
    }

    private func freqAt(x: CGFloat, width: CGFloat) -> UInt32 {
        let w = max(width, 1)
        let frac = max(0, min(1, x / w))
        let offsetHz = (Double(frac) - 0.5) * Double(spanHz)
        let target = Int64(displayCenterHz) + Int64(offsetHz.rounded())
        return UInt32(max(100_000, target))
    }

    private var spectrumHeight: CGFloat {
        switch displayMode {
        case .both: return 88
        case .spectrum: return 134
        default: return 0
        }
    }

    private var waterfallHeight: CGFloat {
        switch displayMode {
        case .both: return 112
        case .waterfall: return 130
        default: return 0
        }
    }

    private var totalPlotHeight: CGFloat {
        spectrumHeight + (displayMode == .both ? 1 : 0) + waterfallHeight
    }

    var body: some View {
        Group {
            if displayMode == .off {
                HStack {
                    Spacer()
                    Text("RF 表示 OFF（省電力モード）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(height: 28)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            } else {
                VStack(spacing: 4) {
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        let h = max(totalPlotHeight, 1)
                        let cursorOffsetFrac = Double(Int64(tunedFreqHz) - Int64(displayCenterHz)) / Double(max(spanHz, 1))
                        let cursorX = w * CGFloat(max(0, min(1, 0.5 + cursorOffsetFrac)))

                        ZStack(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                if displayMode.showsSpectrum {
                                    histogramPane
                                        .frame(width: w, height: spectrumHeight)
                                }
                                if displayMode == .both {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.18))
                                        .frame(width: w, height: 1)
                                }
                                if displayMode.showsWaterfall {
                                    waterfallPane(width: w, height: waterfallHeight)
                                }
                            }

                            // Exact RF carrier tuning cursor across both panes
                            Rectangle()
                                .fill(Color.yellow.opacity(0.9))
                                .frame(width: 1.5, height: h)
                                .offset(x: cursorX - 0.75, y: 0)
                                .allowsHitTesting(false)

                            // Hover crosshair + MHz badge
                            if let hx = state.x {
                                let clampedX = max(0, min(w, hx))
                                let hoverFreq = freqAt(x: clampedX, width: w)
                                Rectangle()
                                    .fill(Color.white.opacity(0.75))
                                    .frame(width: 1, height: h)
                                    .offset(x: clampedX - 0.5, y: 0)
                                    .allowsHitTesting(false)

                                let label = formatFreq(hoverFreq)
                                let badgeX = clampedX > w - 108 ? clampedX - 96 : clampedX + 8
                                Text(label)
                                    .font(.caption2.monospacedDigit().bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
                                    .offset(x: max(4, min(w - 92, badgeX)), y: 6)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(width: w, height: h)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                state.x = loc.x
                            case .ended:
                                state.x = nil
                            }
                        }
                        .gesture(
                            SpatialTapGesture(coordinateSpace: .local)
                                .onEnded { value in
                                    onClickFrequency?(freqAt(x: value.location.x, width: w))
                                }
                        )
                    }
                    .frame(height: totalPlotHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    HStack {
                        let half = Double(spanHz) * 0.5 / 1000.0
                        let qtr = half * 0.5
                        Text(String(format: "-%.0f kHz", half))
                        Spacer()
                        Text(String(format: "-%.0f kHz", qtr))
                        Spacer()
                        Text(formatFreq(displayCenterHz))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(String(format: "+%.0f kHz", qtr))
                        Spacer()
                        Text(String(format: "+%.0f kHz", half))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                }
            }
        }
        .onAppear {
            state.updatePeaks(bins: bins, centerHz: displayCenterHz, spanHz: spanHz)
        }
        .onChange(of: bins) { _, newBins in
            state.updatePeaks(bins: newBins, centerHz: displayCenterHz, spanHz: spanHz)
        }
        .onChange(of: displayCenterHz) { _, newCenter in
            state.updatePeaks(bins: bins, centerHz: newCenter, spanHz: spanHz)
        }
        .onChange(of: spanHz) { _, newSpan in
            state.updatePeaks(bins: bins, centerHz: displayCenterHz, spanHz: newSpan)
        }
    }

    private var histogramPane: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.04, green: 0.08, blue: 0.14)))

            for frac in [0.25, 0.5, 0.75] {
                let y = size.height * frac
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(.white.opacity(0.08)), lineWidth: 1)
            }

            let bars = state.aggregatedBars(from: bins, count: RfAnalyzerState.barCount)
            guard !bars.isEmpty else { return }

            let minDb: Float = -90.0
            let maxDb: Float = -15.0 // matches waterfall thermal scale
            let slotW = size.width / CGFloat(bars.count)
            let gap = min(1.0, max(0.5, slotW * 0.25))
            let barW = max(1.0, slotW - gap)

            var barsPath = Path()
            var peakPath = Path()
            let hasPeaks = state.peakBars.count == bars.count

            for i in 0..<bars.count {
                let x = CGFloat(i) * slotW + gap * 0.5
                let norm = CGFloat(max(0, min(1, (bars[i] - minDb) / (maxDb - minDb))))
                let barH = max(0, size.height * norm)
                if barH > 0.5 {
                    barsPath.addRect(CGRect(x: x, y: size.height - barH, width: barW, height: barH))
                }
                if hasPeaks {
                    let pDb = state.peakBars[i]
                    if pDb > minDb + 1.5 {
                        let pNorm = CGFloat(max(0, min(1, (pDb - minDb) / (maxDb - minDb))))
                        let capY = max(0, min(size.height - 2.0, size.height * (1.0 - pNorm) - 1.0))
                        peakPath.addRect(CGRect(x: x, y: capY, width: barW, height: 2.0))
                    }
                }
            }

            // Single-pass fill matched to waterfall thermal palette (dark blue -> cyan -> yellow -> white)
            let barGradient = Gradient(stops: [
                .init(color: Color(red: 0.07, green: 0.20, blue: 0.50), location: 0.00),
                .init(color: Color(red: 0.07, green: 0.25, blue: 0.65), location: 0.35),
                .init(color: Color(red: 0.20, green: 0.65, blue: 0.80), location: 0.50),
                .init(color: Color(red: 0.89, green: 0.92, blue: 0.38), location: 0.70),
                .init(color: Color.white, location: 1.00),
            ])
            ctx.fill(barsPath, with: .linearGradient(
                barGradient,
                startPoint: CGPoint(x: 0, y: size.height),
                endPoint: CGPoint(x: 0, y: 0)
            ))

            // Single-pass fill for decaying peak-hold caps
            let peakGradient = Gradient(stops: [
                .init(color: Color(red: 0.40, green: 0.85, blue: 1.00).opacity(0.92), location: 0.00),
                .init(color: Color(red: 1.00, green: 0.95, blue: 0.45).opacity(0.95), location: 0.65),
                .init(color: Color.white.opacity(0.98), location: 1.00),
            ])
            ctx.fill(peakPath, with: .linearGradient(
                peakGradient,
                startPoint: CGPoint(x: 0, y: size.height),
                endPoint: CGPoint(x: 0, y: 0)
            ))
        }
    }

    @ViewBuilder
    private func waterfallPane(width: CGFloat, height: CGFloat) -> some View {
        if let img = waterfallImage {
            Image(decorative: img, scale: 1.0)
                .resizable()
                .interpolation(.none)
                .frame(width: width, height: height)
        } else {
            Color(red: 0.04, green: 0.08, blue: 0.14)
                .frame(width: width, height: height)
                .overlay(
                    Text("受信開始で RF ウォーターフォールを表示します")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                )
        }
    }
}
