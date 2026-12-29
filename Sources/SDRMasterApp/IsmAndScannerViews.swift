import AppKit
import SDRMasterCore
import SwiftUI

// MARK: - ISM Band Sensor View

private final class IsmUIState: ObservableObject {
    @Published var freqText: String = "433.920"
}

struct IsmModeView: View {
    @ObservedObject var dataEngine: DataDecoderEngine
    @StateObject private var ui = IsmUIState()

    private var selectedPresetId: String {
        DataFreqPreset.ismPresets.first(where: { $0.freqHz == dataEngine.ismFreqHz })?.id ?? "custom"
    }

    private func timeString(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("周波数", selection: Binding(
                    get: { selectedPresetId },
                    set: { id in
                        guard let p = DataFreqPreset.ismPresets.first(where: { $0.id == id }) else { return }
                        dataEngine.ismFreqHz = p.freqHz
                        ui.freqText = String(format: "%.3f", Double(p.freqHz) / 1_000_000.0)
                        if dataEngine.isRunning { dataEngine.start(mode: .ism) }
                    }
                )) {
                    ForEach(DataFreqPreset.ismPresets) { p in
                        Text(p.label).tag(p.id)
                    }
                    if selectedPresetId == "custom" {
                        Text(String(format: "手動設定 (%.3f MHz)", Double(dataEngine.ismFreqHz) / 1_000_000.0)).tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 340)

                TextField("MHz", text: $ui.freqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 82)
                    .onSubmit {
                        if let mhz = Double(ui.freqText), mhz >= 24.0 && mhz <= 1700.0 {
                            dataEngine.ismFreqHz = UInt32((mhz * 1_000_000.0).rounded())
                            if dataEngine.isRunning { dataEngine.start(mode: .ism) }
                        }
                    }

                Spacer()
                Text("バースト: \(dataEngine.ismBurstsDetected)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Text("復号: \(dataEngine.ismPacketsDecoded)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
            }

            DataRfAnalyzerBox(dataEngine: dataEngine)

            HStack {
                Text("検出センサー / OOK パケット (\(dataEngine.ismReadings.count) 件)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.saveIsmText() }
                    .controlSize(.small)
                    .disabled(dataEngine.ismReadings.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.ismReadings.isEmpty && dataEngine.ismBurstsDetected == 0)
            }

            if dataEngine.ismReadings.isEmpty {
                ContentUnavailableView(
                    "ISM 帯 OOK 信号待機中",
                    systemImage: "sensor.tag.radiowaves.forward",
                    description: Text("温湿度センサー (Nexus-TH / Prologue / Oregon)・リモコン (EV1527/PT2262) や汎用 OOK パケットを自動解析します。")
                )
                .frame(minHeight: 220)
            } else {
                Table(dataEngine.ismReadings) {
                    TableColumn("時刻") { Text(timeString($0.timestamp)).font(.caption2.monospacedDigit()) }
                    TableColumn("プロトコル") { Text($0.protocolName).font(.caption.bold()) }
                    TableColumn("ID") { Text($0.deviceId).font(.caption.monospaced()) }
                    TableColumn("Ch") { Text($0.channel > 0 ? "\($0.channel)" : "-").font(.caption.monospacedDigit()) }
                    TableColumn("温度") { r in
                        Text(r.hasTemp ? String(format: "%.1f°C", r.tempC) : "-").font(.caption.monospacedDigit())
                    }
                    TableColumn("湿度") { r in
                        Text(r.hasHumidity ? "\(r.humidityPct)%" : "-").font(.caption.monospacedDigit())
                    }
                    TableColumn("電池") { r in
                        Text(r.batteryOk == 1 ? "OK" : (r.batteryOk == 0 ? "LOW" : "-"))
                            .font(.caption2.bold())
                            .foregroundStyle(r.batteryOk == 0 ? .red : (r.batteryOk == 1 ? .green : .secondary))
                    }
                    TableColumn("状態") { Text($0.stateText).font(.caption2).lineLimit(1) }
                    TableColumn("RSSI") { Text(String(format: "%.1f dB", $0.rssiDbfs)).font(.caption2.monospacedDigit()) }
                    TableColumn("RAW") { Text($0.rawHex).font(.caption2.monospaced()).lineLimit(1) }
                }
                .frame(minHeight: 240)
            }
        }
        .onAppear {
            ui.freqText = String(format: "%.3f", Double(dataEngine.ismFreqHz) / 1_000_000.0)
        }
    }
}

// MARK: - Wideband Panorama Scanner View

private final class PanoUIState: ObservableObject {
    @Published var startText: String = "118.000"
    @Published var endText: String = "137.000"
    @Published var hoverX: CGFloat? = nil
}

struct PanoramaScannerView: View {
    @ObservedObject var engine: ReceiverEngine
    @ObservedObject var dataEngine: DataDecoderEngine
    let audioEngine: AudioOutputEngine
    @StateObject private var ui = PanoUIState()

    private var selectedPresetId: String {
        PanoBandPreset.presets.first(where: {
            $0.startHz == dataEngine.panoStartHz && $0.endHz == dataEngine.panoEndHz
        })?.id ?? "custom"
    }

    private func applyCustomRange() {
        guard let sMhz = Double(ui.startText), let eMhz = Double(ui.endText),
              sMhz >= 24.0, eMhz <= 1760.0, eMhz > sMhz else { return }
        dataEngine.applyPanoramaRange(
            startHz: UInt32((sMhz * 1_000_000.0).rounded()),
            endHz: UInt32((eMhz * 1_000_000.0).rounded()),
            thresholdDb: dataEngine.panoThresholdDb
        )
    }

    private func jumpToFreq(_ freqHz: UInt32) {
        audioEngine.reset()
        let section = dataEngine.jumpFromScannerToListen(freqHz: freqHz)
        if section == .amateur {
            engine.switchMode(.amateur)
        } else {
            engine.switchMode(.other)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker("帯域プリセット", selection: Binding(
                    get: { selectedPresetId },
                    set: { id in
                        guard let p = PanoBandPreset.presets.first(where: { $0.id == id }) else { return }
                        ui.startText = String(format: "%.3f", Double(p.startHz) / 1_000_000.0)
                        ui.endText = String(format: "%.3f", Double(p.endHz) / 1_000_000.0)
                        dataEngine.applyPanoramaRange(startHz: p.startHz, endHz: p.endHz, thresholdDb: dataEngine.panoThresholdDb)
                    }
                )) {
                    ForEach(PanoBandPreset.presets) { p in
                        Text(p.label).tag(p.id)
                    }
                    if selectedPresetId == "custom" {
                        Text("カスタム帯域").tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 265)

                TextField("開始", text: $ui.startText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .onSubmit { applyCustomRange() }
                Text("–").foregroundStyle(.secondary)
                TextField("終了", text: $ui.endText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .onSubmit { applyCustomRange() }
                Text("MHz").font(.caption).foregroundStyle(.secondary)
                Button("適用") { applyCustomRange() }
                    .controlSize(.small)
                Spacer()
            }

            HStack(spacing: 12) {
                ProgressView(value: Double(dataEngine.panoSweepProgress))
                    .frame(width: 140)
                Text(String(format: "掃引: %llu 回 · 現在 %.2f MHz", dataEngine.panoSweepsCompleted, Double(dataEngine.panoCurrentHopHz) / 1_000_000.0))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("ピーク検出閾値").font(.caption).foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(dataEngine.panoThresholdDb) },
                        set: { v in
                            dataEngine.panoThresholdDb = Float(v)
                            dataEngine.applyPanoramaRange(startHz: dataEngine.panoStartHz, endHz: dataEngine.panoEndHz, thresholdDb: Float(v))
                        }
                    ),
                    in: -75...(-10)
                )
                .frame(width: 110)
                Text(String(format: "%.0f dB", dataEngine.panoThresholdDb))
                    .font(.caption2.monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
            }

            GroupBox {
                VStack(spacing: 4) {
                    HStack {
                        Text("広帯域パノラマ スペクトラム & ウォーターフォール（クリックでその周波数を受信）")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("PNG保存") { dataEngine.savePanoWaterfallPNG() }
                            .controlSize(.small)
                            .disabled(dataEngine.panoWaterfallImage == nil)
                        Button("CLEAR") { dataEngine.clearPanorama() }
                            .controlSize(.small)
                    }

                    PanoSpectrumWaterfallView(
                        liveBins: dataEngine.panoLiveBins,
                        peakBins: dataEngine.panoPeakBins,
                        waterfallImage: dataEngine.panoWaterfallImage,
                        startHz: dataEngine.panoStartHz,
                        endHz: dataEngine.panoEndHz,
                        thresholdDb: dataEngine.panoThresholdDb,
                        hoverX: $ui.hoverX
                    ) { clickedHz in
                        jumpToFreq(clickedHz)
                    }
                }
            }

            HStack {
                Text("検出ピーク一覧 (\(dataEngine.panoPeaks.count) 波)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.savePanoPeaksText() }
                    .controlSize(.small)
                    .disabled(dataEngine.panoPeaks.isEmpty)
                Button("CLEAR") { dataEngine.clearPanorama() }
                    .controlSize(.small)
                    .disabled(dataEngine.panoPeaks.isEmpty)
            }

            Table(dataEngine.panoPeaks) {
                TableColumn("周波数") { Text($0.freqMHzString).font(.caption.monospacedDigit().bold()) }
                TableColumn("現在") { Text(String(format: "%.1f dB", $0.powerDb)).font(.caption.monospacedDigit()) }
                TableColumn("ピーク") { Text(String(format: "%.1f dB", $0.peakDb)).font(.caption.monospacedDigit()) }
                TableColumn("回数") { Text("\($0.hits)").font(.caption2.monospacedDigit()) }
                TableColumn("操作") { peak in
                    Button("受信") { jumpToFreq(peak.freqHz) }
                        .controlSize(.mini)
                }
            }
            .frame(minHeight: 190)
        }
        .onAppear {
            ui.startText = String(format: "%.3f", Double(dataEngine.panoStartHz) / 1_000_000.0)
            ui.endText = String(format: "%.3f", Double(dataEngine.panoEndHz) / 1_000_000.0)
        }
    }
}

private struct PanoSpectrumWaterfallView: View {
    let liveBins: [Float]
    let peakBins: [Float]
    let waterfallImage: CGImage?
    let startHz: UInt32
    let endHz: UInt32
    let thresholdDb: Float
    @Binding var hoverX: CGFloat?
    let onClickFreq: (UInt32) -> Void

    private func freqAt(x: CGFloat, width: CGFloat) -> UInt32 {
        let frac = max(0, min(1, x / max(width, 1)))
        let span = Double(endHz > startHz ? endHz - startHz : 1)
        return UInt32(Double(startHz) + frac * span)
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let specH: CGFloat = 110
                let wfH: CGFloat = 125
                let totalH = specH + 1 + wfH

                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        Canvas { ctx, size in
                            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.04, green: 0.08, blue: 0.14)))
                            let minDb: Float = -90
                            let maxDb: Float = -15

                            // Threshold dashed line
                            let thrNorm = CGFloat(max(0, min(1, (thresholdDb - minDb) / (maxDb - minDb))))
                            let thrY = size.height * (1.0 - thrNorm)
                            var tp = Path()
                            tp.move(to: CGPoint(x: 0, y: thrY))
                            tp.addLine(to: CGPoint(x: size.width, y: thrY))
                            ctx.stroke(tp, with: .color(Color.orange.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                            // Live spectrum fill & stroke
                            if liveBins.count >= 2 {
                                var fill = Path()
                                var line = Path()
                                fill.move(to: CGPoint(x: 0, y: size.height))
                                for (i, db) in liveBins.enumerated() {
                                    let x = size.width * CGFloat(i) / CGFloat(liveBins.count - 1)
                                    let norm = CGFloat(max(0, min(1, (db - minDb) / (maxDb - minDb))))
                                    let y = size.height * (1.0 - norm)
                                    if i == 0 { line.move(to: CGPoint(x: x, y: y)) }
                                    else { line.addLine(to: CGPoint(x: x, y: y)) }
                                    fill.addLine(to: CGPoint(x: x, y: y))
                                }
                                fill.addLine(to: CGPoint(x: size.width, y: size.height))
                                fill.closeSubpath()
                                ctx.fill(fill, with: .color(Color.cyan.opacity(0.25)))
                                ctx.stroke(line, with: .color(Color(red: 0.30, green: 0.92, blue: 0.95)), lineWidth: 1.2)
                            }

                            // Peak-hold yellow line
                            if peakBins.count >= 2 {
                                var pl = Path()
                                for (i, db) in peakBins.enumerated() {
                                    let x = size.width * CGFloat(i) / CGFloat(peakBins.count - 1)
                                    let norm = CGFloat(max(0, min(1, (db - minDb) / (maxDb - minDb))))
                                    let y = size.height * (1.0 - norm)
                                    if i == 0 { pl.move(to: CGPoint(x: x, y: y)) }
                                    else { pl.addLine(to: CGPoint(x: x, y: y)) }
                                }
                                ctx.stroke(pl, with: .color(Color.yellow.opacity(0.75)), lineWidth: 1.0)
                            }
                        }
                        .frame(width: w, height: specH)

                        Rectangle().fill(Color.white.opacity(0.18)).frame(width: w, height: 1)

                        if let img = waterfallImage {
                            Image(decorative: img, scale: 1.0)
                                .resizable()
                                .interpolation(.none)
                                .frame(width: w, height: wfH)
                        } else {
                            Color(red: 0.04, green: 0.08, blue: 0.14)
                                .frame(width: w, height: wfH)
                                .overlay(Text("掃引開始で広帯域ウォーターフォールを描画します").font(.caption).foregroundStyle(.secondary))
                        }
                    }

                    if let hx = hoverX {
                        let clamped = max(0, min(w, hx))
                        let hf = freqAt(x: clamped, width: w)
                        Rectangle().fill(Color.white.opacity(0.75)).frame(width: 1, height: totalH).offset(x: clamped, y: 0).allowsHitTesting(false)
                        let badgeX = clamped > w - 108 ? clamped - 96 : clamped + 8
                        Text(String(format: "%.3f MHz", Double(hf) / 1_000_000.0))
                            .font(.caption2.monospacedDigit().bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
                            .offset(x: max(4, min(w - 92, badgeX)), y: 6)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc): hoverX = loc.x
                    case .ended: hoverX = nil
                    }
                }
                .gesture(
                    SpatialTapGesture(coordinateSpace: .local)
                        .onEnded { val in
                            onClickFreq(freqAt(x: val.location.x, width: w))
                        }
                )
            }
            .frame(height: 236)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                let s = Double(startHz) / 1_000_000.0
                let e = Double(endHz) / 1_000_000.0
                let m = 0.5 * (s + e)
                Text(String(format: "%.2f MHz", s))
                Spacer()
                Text(String(format: "%.2f MHz", 0.5 * (s + m)))
                Spacer()
                Text(String(format: "%.2f MHz", m)).foregroundStyle(.primary)
                Spacer()
                Text(String(format: "%.2f MHz", 0.5 * (m + e)))
                Spacer()
                Text(String(format: "%.2f MHz", e))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
    }
}
