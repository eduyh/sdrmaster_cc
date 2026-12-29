import AppKit
import SDRMasterCore
import SwiftUI

// MARK: - SSTV View

private final class SstvUIState: ObservableObject {
    @Published var freqText: String = "145.800"
}

struct SstvModeView: View {
    @ObservedObject var dataEngine: DataDecoderEngine
    @StateObject private var ui = SstvUIState()

    private var selectedPresetId: String {
        DataFreqPreset.sstvPresets.first(where: { $0.freqHz == dataEngine.sstvFreqHz })?.id ?? "custom"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("周波数", selection: Binding(
                    get: { selectedPresetId },
                    set: { id in
                        guard let p = DataFreqPreset.sstvPresets.first(where: { $0.id == id }) else { return }
                        dataEngine.sstvFreqHz = p.freqHz
                        dataEngine.sstvRxMod = SstvRxMod.defaultFor(freqHz: p.freqHz)
                        ui.freqText = String(format: "%.3f", Double(p.freqHz) / 1_000_000.0)
                        if dataEngine.isRunning { dataEngine.start(mode: .sstv) }
                    }
                )) {
                    ForEach(DataFreqPreset.sstvPresets) { p in
                        Text(p.label).tag(p.id)
                    }
                    if selectedPresetId == "custom" {
                        Text(String(format: "手動設定 (%.3f MHz)", Double(dataEngine.sstvFreqHz) / 1_000_000.0)).tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 280)

                TextField("MHz", text: $ui.freqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 82)
                    .onSubmit {
                        if let mhz = Double(ui.freqText), mhz >= 1.0 && mhz <= 1700.0 {
                            dataEngine.sstvFreqHz = UInt32((mhz * 1_000_000.0).rounded())
                            if dataEngine.isRunning { dataEngine.start(mode: .sstv) }
                        }
                    }

                Picker("変調", selection: Binding(
                    get: { dataEngine.sstvRxMod },
                    set: { mod in
                        dataEngine.sstvRxMod = mod
                        if dataEngine.isRunning { dataEngine.start(mode: .sstv) }
                    }
                )) {
                    ForEach(SstvRxMod.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                Spacer()
            }

            HStack(spacing: 10) {
                Picker("方式", selection: Binding(
                    get: { dataEngine.sstvFormat },
                    set: { f in dataEngine.updateSstvConfig(format: f, slantPpm: dataEngine.sstvSlantPpm) }
                )) {
                    ForEach(SstvFormat.allCases) { f in
                        Text(f.displayName).tag(f)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 210)

                Button("手動開始") { dataEngine.sstvForceStart() }
                    .controlSize(.small)
                Button("手動停止") { dataEngine.sstvForceStop() }
                    .controlSize(.small)

                Spacer()
                HStack(spacing: 6) {
                    Text("傾き").font(.caption)
                    Slider(
                        value: Binding(
                            get: { Double(dataEngine.sstvSlantPpm) },
                            set: { dataEngine.updateSstvConfig(format: dataEngine.sstvFormat, slantPpm: Float($0)) }
                        ),
                        in: -2000...2000
                    )
                    .frame(width: 120)
                    Text(String(format: "%.0f ppm", dataEngine.sstvSlantPpm))
                        .font(.caption2.monospacedDigit())
                        .frame(width: 58, alignment: .trailing)
                }
            }

            HStack(spacing: 10) {
                Text(dataEngine.sstvStatus.stateLabel)
                    .font(.caption2.bold())
                    .foregroundStyle(dataEngine.sstvStatus.stateCode == 3 ? .white : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(dataEngine.sstvStatus.stateCode == 3 ? Color.green : Color.secondary.opacity(0.18), in: Capsule())
                Text("VIS: \(dataEngine.sstvStatus.visCode)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Text("ライン: \(dataEngine.sstvStatus.currentLine) / \(dataEngine.sstvStatus.height)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Text(String(format: "%.0f Hz", dataEngine.sstvStatus.instFreqHz))
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Text("完了: \(dataEngine.sstvStatus.imagesDecoded) 枚")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Spacer()
            }

            DataRfAnalyzerBox(dataEngine: dataEngine)

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("SSTV 受信画像" + (dataEngine.sstvStatus.activeMode != .auto ? " (\(dataEngine.sstvStatus.activeMode.displayName))" : ""))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("PNG保存") { dataEngine.saveSstvPNG() }
                            .controlSize(.small)
                            .disabled(dataEngine.sstvImage == nil)
                        Button("CLEAR") { dataEngine.clearSstvImage() }
                            .controlSize(.small)
                            .disabled(dataEngine.sstvImage == nil)
                    }
                    if let img = dataEngine.sstvImage {
                        Image(decorative: img, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, minHeight: 260, maxHeight: 420)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Text("1900 Hz リーダー＋VIS コードを自動検出し、Martin / Scottie / Robot36 / PD120 画像を描画します。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 220)
                    }
                }
            }
        }
        .onAppear {
            ui.freqText = String(format: "%.3f", Double(dataEngine.sstvFreqHz) / 1_000_000.0)
        }
    }
}

// MARK: - WSPR View

private final class WsprUIState: ObservableObject {
    @Published var freqText: String = "144.4890"
    @Published var qthGridText: String = ""
    @Published var wsprRadarRange: RadarRangeOption = .auto
}

struct WsprModeView: View {
    @ObservedObject var engine: ReceiverEngine
    @ObservedObject var dataEngine: DataDecoderEngine
    @StateObject private var ui = WsprUIState()

    private var selectedPresetId: String {
        DataFreqPreset.wsprPresets.first(where: { $0.freqHz == dataEngine.wsprFreqHz })?.id ?? "custom"
    }

    private func utcTimeString(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        df.timeZone = TimeZone(secondsFromGMT: 0)
        return df.string(from: date)
    }

    private func distanceKm(toGrid grid: String) -> String {
        guard engine.settings.hasStationLocation,
              let coord = MaidenheadGrid.toCoordinate(grid) else { return "-" }
        let km = MaidenheadGrid.distanceKm(
            fromLat: engine.settings.stationLatitude,
            fromLon: engine.settings.stationLongitude,
            toLat: coord.lat,
            toLon: coord.lon
        )
        return String(format: "%.0f km", km)
    }

    private func wsprTargetsList() -> [RadarTarget] {
        var seen = Set<String>()
        var out: [RadarTarget] = []
        for sp in dataEngine.wsprSpots {
            guard !seen.contains(sp.callsign),
                  let coord = MaidenheadGrid.toCoordinate(sp.grid) else { continue }
            seen.insert(sp.callsign)
            let col: Color = sp.snrDb >= -10 ? .green : (sp.snrDb >= -20 ? .yellow : .orange)
            out.append(RadarTarget(
                id: sp.callsign,
                lat: coord.lat,
                lon: coord.lon,
                label: "\(sp.callsign) (\(sp.grid))",
                color: col
            ))
        }
        return out
    }

    private func wsprCenter(for targets: [RadarTarget]) -> (lat: Double, lon: Double) {
        if engine.settings.hasStationLocation || targets.isEmpty {
            return (engine.settings.stationLatitude, engine.settings.stationLongitude)
        }
        let avgLat = targets.map(\.lat).reduce(0, +) / Double(targets.count)
        let avgLon = targets.map(\.lon).reduce(0, +) / Double(targets.count)
        return (avgLat, avgLon)
    }

    private func wsprMaxDistanceKm(targets: [RadarTarget]) -> Double? {
        guard engine.settings.hasStationLocation, !targets.isEmpty else { return nil }
        return targets.map {
            MaidenheadGrid.distanceKm(
                fromLat: engine.settings.stationLatitude,
                fromLon: engine.settings.stationLongitude,
                toLat: $0.lat,
                toLon: $0.lon
            )
        }.max()
    }

    var body: some View {
        let targets = wsprTargetsList()
        let center = wsprCenter(for: targets)
        let effectiveKm = RadarRangeOption.resolveKm(
            option: ui.wsprRadarRange,
            defaultKm: 2000,
            centerLat: center.lat,
            centerLon: center.lon,
            targets: targets
        )
        let maxKm = wsprMaxDistanceKm(targets: targets)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("バンド", selection: Binding(
                    get: { selectedPresetId },
                    set: { id in
                        guard let p = DataFreqPreset.wsprPresets.first(where: { $0.id == id }) else { return }
                        dataEngine.wsprFreqHz = p.freqHz
                        ui.freqText = String(format: "%.4f", Double(p.freqHz) / 1_000_000.0)
                        if dataEngine.isRunning { dataEngine.start(mode: .wspr) }
                    }
                )) {
                    ForEach(DataFreqPreset.wsprPresets) { p in
                        Text(p.label).tag(p.id)
                    }
                    if selectedPresetId == "custom" {
                        Text(String(format: "手動設定 (%.4f MHz)", Double(dataEngine.wsprFreqHz) / 1_000_000.0)).tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 260)

                TextField("MHz", text: $ui.freqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .onSubmit {
                        if let mhz = Double(ui.freqText), mhz >= 0.5 && mhz <= 1700.0 {
                            dataEngine.wsprFreqHz = UInt32((mhz * 1_000_000.0).rounded())
                            if dataEngine.isRunning { dataEngine.start(mode: .wspr) }
                        }
                    }

                Button("今すぐ復号") { dataEngine.wsprForceDecodeNow() }
                    .controlSize(.small)
                    .disabled(!dataEngine.isRunning)
                Spacer()
            }

            HStack(spacing: 12) {
                ProgressView(value: Double(dataEngine.wsprStatus.slotProgress))
                    .frame(width: 180)
                Text("UTC 2分スロット残 \(dataEngine.wsprStatus.slotSecondsRemaining)s")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(dataEngine.wsprStatus.isDecoding ? "復号中" : "蓄積中")
                    .font(.caption2.bold())
                    .foregroundStyle(dataEngine.wsprStatus.isDecoding ? .white : .secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(dataEngine.wsprStatus.isDecoding ? Color.green : Color.secondary.opacity(0.18), in: Capsule())
                Text("直前: \(dataEngine.wsprStatus.lastSlotDecoded) 件")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Text("累計: \(dataEngine.wsprStatus.totalDecoded) 件")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Spacer()
            }

            QthRadarControlBar(
                engine: engine,
                dataEngine: dataEngine,
                qthGridText: $ui.qthGridText,
                range: $ui.wsprRadarRange,
                effectiveRangeKm: effectiveKm
            )

            HStack(spacing: 14) {
                RadarCanvas(
                    defaultLat: engine.settings.stationLatitude,
                    defaultLon: engine.settings.stationLongitude,
                    centerFixed: engine.settings.hasStationLocation,
                    centerLabel: engine.settings.stationGridLocator,
                    rangeKm: effectiveKm,
                    isAutoRange: ui.wsprRadarRange == .auto,
                    showMap: dataEngine.showRadarMap,
                    hideLabels: dataEngine.hideRadarLabels,
                    drawPathsFromCenter: engine.settings.hasStationLocation,
                    legendItems: [
                        RadarLegendItem(id: "hi", label: "≥-10dB", color: .green, isDiamond: false),
                        RadarLegendItem(id: "mid", label: "-20..-10", color: .yellow, isDiamond: false),
                        RadarLegendItem(id: "lo", label: "<-20dB", color: .orange, isDiamond: false),
                    ],
                    targets: targets
                )
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("受信局数").font(.caption2).foregroundStyle(.secondary)
                        Text("\(targets.count) 局").font(.title3.bold().monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("最遠距離").font(.caption2).foregroundStyle(.secondary)
                        Text(maxKm.map { String(format: "%.0f km", $0) } ?? "-").font(.title3.bold().monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("累計スポット").font(.caption2).foregroundStyle(.secondary)
                        Text("\(dataEngine.wsprStatus.totalDecoded)").font(.title3.bold().monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    Spacer()
                }
                .frame(width: 150)
            }

            GroupBox {
                VStack(spacing: 4) {
                    HStack {
                        Text("WSPR サブバンド ウォーターフォール (1350–1650 Hz)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("PNG保存") { dataEngine.saveWsprWaterfallPNG() }
                            .controlSize(.small)
                            .disabled(dataEngine.wsprWaterfallImage == nil)
                        Button("CLEAR") { dataEngine.clearWsprWaterfall() }
                            .controlSize(.small)
                            .disabled(dataEngine.wsprWaterfallImage == nil)
                    }
                    if let img = dataEngine.wsprWaterfallImage {
                        Image(decorative: img, scale: 1.0)
                            .resizable()
                            .interpolation(.none)
                            .frame(maxWidth: .infinity, minHeight: 110, maxHeight: 130)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Rectangle()
                            .fill(Color(red: 0.04, green: 0.08, blue: 0.14))
                            .frame(maxWidth: .infinity, minHeight: 110, maxHeight: 130)
                            .overlay(Text("受信開始で WSPR ウォーターフォールを表示します").font(.caption).foregroundStyle(.secondary))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    HStack {
                        Text("1350 Hz"); Spacer(); Text("1425 Hz"); Spacer(); Text("1500 Hz"); Spacer(); Text("1575 Hz"); Spacer(); Text("1650 Hz")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            DataRfAnalyzerBox(dataEngine: dataEngine)

            HStack {
                Text("受信スポット (\(dataEngine.wsprSpots.count) 件)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.saveWsprText() }
                    .controlSize(.small)
                    .disabled(dataEngine.wsprSpots.isEmpty)
                Button("CLEAR") { dataEngine.wsprSpots = [] }
                    .controlSize(.small)
                    .disabled(dataEngine.wsprSpots.isEmpty)
            }

            Table(dataEngine.wsprSpots) {
                TableColumn("UTC") { Text(utcTimeString($0.timestamp)).font(.caption.monospacedDigit()) }
                TableColumn("SNR") { Text(String(format: "%+.1f dB", $0.snrDb)).font(.caption.monospacedDigit()) }
                TableColumn("DT") { Text(String(format: "%+.1f s", $0.dtSec)).font(.caption.monospacedDigit()) }
                TableColumn("周波数") { sp in
                    Text(String(format: "%.6f", Double(sp.bandFreqHz) / 1_000_000.0 + Double(sp.freqHz) / 1_000_000.0))
                        .font(.caption.monospacedDigit())
                }
                TableColumn("コールサイン") { Text($0.callsign).font(.caption.monospaced().bold()) }
                TableColumn("Grid") { Text($0.grid).font(.caption.monospaced()) }
                TableColumn("出力") { Text("\($0.powerDbm) dBm").font(.caption.monospacedDigit()) }
                TableColumn("距離") { Text(distanceKm(toGrid: $0.grid)).font(.caption2.monospacedDigit()) }
            }
            .frame(minHeight: 210)
        }
        .onAppear {
            ui.freqText = String(format: "%.4f", Double(dataEngine.wsprFreqHz) / 1_000_000.0)
            ui.qthGridText = engine.settings.stationGridLocator
        }
        .onChange(of: engine.settings.stationGridLocator) { _, newGrid in
            if ui.qthGridText != newGrid {
                ui.qthGridText = newGrid
            }
        }
    }
}

// MARK: - RTTY / BPSK31 View

private final class RttyUIState: ObservableObject {
    @Published var freqText: String = "430.500"
}

struct RttyPskModeView: View {
    @ObservedObject var dataEngine: DataDecoderEngine
    @StateObject private var ui = RttyUIState()

    private var selectedPresetId: String {
        DataFreqPreset.rttyPresets.first(where: { $0.freqHz == dataEngine.rttyFreqHz })?.id ?? "custom"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("方式", selection: Binding(
                    get: { dataEngine.rttySubMode },
                    set: { m in
                        dataEngine.rttySubMode = m
                        dataEngine.updateRttyPskConfig()
                    }
                )) {
                    ForEach(RttyPskSubMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)

                Picker("周波数", selection: Binding(
                    get: { selectedPresetId },
                    set: { id in
                        guard let p = DataFreqPreset.rttyPresets.first(where: { $0.id == id }) else { return }
                        dataEngine.rttyFreqHz = p.freqHz
                        dataEngine.rttySubMode = p.label.contains("PSK31") ? .bpsk31 : .rtty
                        ui.freqText = String(format: "%.3f", Double(p.freqHz) / 1_000_000.0)
                        if dataEngine.isRunning { dataEngine.start(mode: .rtty) }
                        else { dataEngine.updateRttyPskConfig() }
                    }
                )) {
                    ForEach(DataFreqPreset.rttyPresets) { p in
                        Text(p.label).tag(p.id)
                    }
                    if selectedPresetId == "custom" {
                        Text(String(format: "手動設定 (%.3f MHz)", Double(dataEngine.rttyFreqHz) / 1_000_000.0)).tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 250)

                TextField("MHz", text: $ui.freqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 82)
                    .onSubmit {
                        if let mhz = Double(ui.freqText), mhz >= 0.5 && mhz <= 1700.0 {
                            dataEngine.rttyFreqHz = UInt32((mhz * 1_000_000.0).rounded())
                            if dataEngine.isRunning { dataEngine.start(mode: .rtty) }
                        }
                    }
                Spacer()
            }

            if dataEngine.rttySubMode == .rtty {
                HStack(spacing: 10) {
                    Picker("ボーレート", selection: Binding(
                        get: { dataEngine.rttyBaud },
                        set: { b in dataEngine.rttyBaud = b; dataEngine.updateRttyPskConfig() }
                    )) {
                        Text("45.45").tag(Float(45.45))
                        Text("50").tag(Float(50))
                        Text("75").tag(Float(75))
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)

                    Picker("シフト", selection: Binding(
                        get: { dataEngine.rttyShiftHz },
                        set: { s in dataEngine.rttyShiftHz = s; dataEngine.updateRttyPskConfig() }
                    )) {
                        Text("170 Hz").tag(Float(170))
                        Text("425 Hz").tag(Float(425))
                        Text("850 Hz").tag(Float(850))
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)

                    Toggle("極性反転", isOn: Binding(
                        get: { dataEngine.rttyInvert },
                        set: { v in dataEngine.rttyInvert = v; dataEngine.updateRttyPskConfig() }
                    ))
                    .toggleStyle(.checkbox).font(.caption)

                    Toggle("USOS", isOn: Binding(
                        get: { dataEngine.rttyUsos },
                        set: { v in dataEngine.rttyUsos = v; dataEngine.updateRttyPskConfig() }
                    ))
                    .toggleStyle(.checkbox).font(.caption)
                    Spacer()
                }
            } else {
                HStack(spacing: 12) {
                    Toggle("AFC 自動追従 (±35 Hz)", isOn: Binding(
                        get: { dataEngine.pskAfc },
                        set: { v in dataEngine.pskAfc = v; dataEngine.updateRttyPskConfig() }
                    ))
                    .toggleStyle(.checkbox).font(.caption)
                    Text(String(format: "ロック周波数: %.1f Hz", dataEngine.rttyStatus.carrierHz))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }

            // Clickable audio spectrum (200..2800 Hz)
            GroupBox {
                VStack(spacing: 4) {
                    HStack {
                        Text("音声チューニングスコープ (200–2800 Hz · クリックで選択)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(dataEngine.rttyStatus.carrierDetected ? "CARRIER" : "待機")
                            .font(.caption2.bold())
                            .foregroundStyle(dataEngine.rttyStatus.carrierDetected ? .white : .secondary)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(dataEngine.rttyStatus.carrierDetected ? Color.green : Color.secondary.opacity(0.18), in: Capsule())
                        Text(String(format: "中心 %.0f Hz · SNR %.1f dB", dataEngine.rttyCenterHz, dataEngine.rttyStatus.snrDb))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    RttyAudioSpectrumBar(
                        bins: dataEngine.rttyAudioSpectrum,
                        centerHz: dataEngine.rttyCenterHz,
                        shiftHz: dataEngine.rttySubMode == .rtty ? dataEngine.rttyShiftHz : 0
                    ) { hz in
                        dataEngine.rttyCenterHz = hz
                        dataEngine.updateRttyPskConfig()
                    }
                    .frame(height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }

            DataRfAnalyzerBox(dataEngine: dataEngine)

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(dataEngine.rttySubMode.displayName) 受信テキスト (\(dataEngine.rttyStatus.charsDecoded) 文字)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("TXT保存") { dataEngine.saveRttyPskText() }
                            .controlSize(.small)
                            .disabled(dataEngine.rttyLiveText.isEmpty)
                        Button("CLEAR") { dataEngine.clearRttyLog() }
                            .controlSize(.small)
                            .disabled(dataEngine.rttyLiveText.isEmpty)
                    }
                    ScrollView {
                        Text(dataEngine.rttyLiveText.isEmpty ? "受信待機中 — 音声スコープをクリックしてキャリアに合わせます。" : dataEngine.rttyLiveText)
                            .font(.system(size: 13, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(6)
                    }
                    .frame(minHeight: 160, maxHeight: 260)
                }
            }
        }
        .onAppear {
            ui.freqText = String(format: "%.3f", Double(dataEngine.rttyFreqHz) / 1_000_000.0)
        }
    }
}

private struct RttyAudioSpectrumBar: View {
    let bins: [Float]
    let centerHz: Float
    let shiftHz: Float
    let onSelectHz: (Float) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.04, green: 0.08, blue: 0.14)))
                guard bins.count >= 2 else { return }
                let minDb: Float = -80
                let maxDb: Float = 0
                var line = Path()
                var fill = Path()
                fill.move(to: CGPoint(x: 0, y: size.height))
                for (i, db) in bins.enumerated() {
                    let x = size.width * CGFloat(i) / CGFloat(bins.count - 1)
                    let norm = CGFloat(max(0, min(1, (db - minDb) / (maxDb - minDb))))
                    let y = size.height * (1.0 - norm)
                    if i == 0 { line.move(to: CGPoint(x: x, y: y)) }
                    else { line.addLine(to: CGPoint(x: x, y: y)) }
                    fill.addLine(to: CGPoint(x: x, y: y))
                }
                fill.addLine(to: CGPoint(x: size.width, y: size.height))
                fill.closeSubpath()
                ctx.fill(fill, with: .color(Color.cyan.opacity(0.20)))
                ctx.stroke(line, with: .color(Color.cyan), lineWidth: 1.4)

                // Mark / carrier line
                let mFrac = CGFloat(max(0, min(1, (centerHz - 200.0) / 2600.0)))
                let mx = size.width * mFrac
                var mp = Path()
                mp.move(to: CGPoint(x: mx, y: 0))
                mp.addLine(to: CGPoint(x: mx, y: size.height))
                ctx.stroke(mp, with: .color(Color.yellow.opacity(0.9)), lineWidth: 1.8)

                // Space line for RTTY
                if shiftHz > 0 {
                    let sFrac = CGFloat(max(0, min(1, (centerHz - shiftHz - 200.0) / 2600.0)))
                    let sx = size.width * sFrac
                    var sp = Path()
                    sp.move(to: CGPoint(x: sx, y: 0))
                    sp.addLine(to: CGPoint(x: sx, y: size.height))
                    ctx.stroke(sp, with: .color(Color.orange.opacity(0.85)), lineWidth: 1.6)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let frac = max(0, min(1, value.location.x / max(geo.size.width, 1)))
                        let hz = Float(200.0 + Double(frac) * 2600.0)
                        onSelectHz(hz)
                    }
            )
        }
    }
}
