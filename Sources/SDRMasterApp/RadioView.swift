import AppKit
import SDRMasterCore
import SwiftUI

private final class RadioUIState: ObservableObject {
    @Published var volume: Double = 0.85
    @Published var isMuted: Bool = false
    @Published var freqInputText: String = "80.2"
    @Published var bookmarkName: String = ""
    @Published var showBookmarkPrompt: Bool = false
    @Published var showRadioProgramSheet: Bool = false
    @Published var showRadioScanSheet: Bool = false
    @Published var showRecordingSettingsSheet: Bool = false
    @Published var nowTick: Date = Date()
    private var tickTimer: Timer?

    func startTick() {
        tickTimer?.invalidate()
        nowTick = Date()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.nowTick = Date()
            }
        }
    }

    func stopTick() {
        tickTimer?.invalidate()
        tickTimer = nil
    }
}

struct RadioView: View {
    @ObservedObject var engine: ReceiverEngine
    let audioEngine: AudioOutputEngine
    @StateObject private var ui = RadioUIState()

    var body: some View {
        FixedSidebarSplitView {
            presetSidebar
        } detail: {
            tunerDetail
        }
        .onAppear {
            audioEngine.volume = Float(ui.volume)
            audioEngine.isMuted = ui.isMuted
            syncFreqText()
            ui.startTick()
        }
        .onDisappear {
            ui.stopTick()
        }
        .onChange(of: ui.volume) { _, v in audioEngine.volume = Float(v) }
        .onChange(of: ui.isMuted) { _, m in audioEngine.isMuted = m }
        .onChange(of: engine.radioFrequencyHz) { _, _ in syncFreqText() }
        .sheet(isPresented: $ui.showRadioProgramSheet) {
            RadioProgramSheetView(engine: engine, audioEngine: audioEngine)
        }
        .sheet(isPresented: $ui.showRadioScanSheet) {
            RadioScanSheet(engine: engine, audioEngine: audioEngine)
        }
        .sheet(isPresented: $ui.showRecordingSettingsSheet) {
            RadioRecordingSettingsSheet(engine: engine)
        }
        .alert("お気に入り登録", isPresented: $ui.showBookmarkPrompt) {
            TextField("局名", text: $ui.bookmarkName)
            Button("保存") {
                engine.addRadioBookmark(name: ui.bookmarkName)
                ui.bookmarkName = ""
            }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private func syncFreqText() {
        if engine.radioBand == .am {
            ui.freqInputText = "\(engine.radioFrequencyHz / 1000)"
        } else {
            ui.freqInputText = String(format: "%.3f", Double(engine.radioFrequencyHz) / 1_000_000.0)
        }
    }

    private var presetSidebar: some View {
        VStack(spacing: 0) {
            SidebarHeaderBar {
                Text("プリセット")
                    .font(.headline)
                Spacer()
                Button {
                    ui.bookmarkName = engine.radioCurrentStationName
                    ui.showBookmarkPrompt = true
                } label: {
                    Image(systemName: "star.badge.plus")
                }
                .buttonStyle(.borderless)
                .help("現在の周波数を登録")
            }

            Divider()

            List {
                ForEach(RadioBand.allCases) { band in
                    let items = engine.radioPresets.filter { $0.band == band }
                    if !items.isEmpty {
                        Section(band.displayName) {
                            ForEach(items) { preset in
                                Button {
                                    audioEngine.reset()
                                    engine.tuneRadio(freqHz: preset.freqHz, mode: preset.mode, band: preset.band, stationName: preset.name)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(preset.name)
                                                .font(.callout.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(preset.frequencyLabel) · \(preset.mode.displayName)")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                            if engine.settings.radioProgramXmlEnabled,
                                               let cur = engine.radioGuide(for: preset)?.currentProgram(at: ui.nowTick) {
                                                Text(cur.title)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        if engine.radioIsPlaying && engine.radioFrequencyHz == preset.freqHz {
                                            Circle().fill(.green).frame(width: 7, height: 7)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        engine.startHeadlessRadioRecording(
                                            freqHz: preset.freqHz,
                                            band: preset.band,
                                            mode: preset.mode,
                                            stationName: preset.name
                                        )
                                    } label: {
                                        Label("聴取せず録音（ヘッドレス）", systemImage: "record.circle")
                                    }
                                    Divider()
                                    Button("削除", role: .destructive) {
                                        engine.removeRadioPreset(id: preset.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()

            VStack(spacing: 8) {
                Button {
                    ui.showRadioScanSheet = true
                } label: {
                    Label("チャンネルスキャン", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)

                Button {
                    ui.showRecordingSettingsSheet = true
                } label: {
                    let activeResCount = engine.radioReservations.filter {
                        $0.status == .scheduled || $0.status == .preTuning || $0.status == .recording
                    }.count
                    let autoMin = engine.radioRecordAutoStopMinutes
                    let title: String = {
                        if activeResCount > 0 { return "録音設定 (\(activeResCount))" }
                        if autoMin > 0 { return "録音設定 (\(autoMin)分)" }
                        return "録音設定"
                    }()
                    let icon: String = {
                        if activeResCount > 0 { return "clock.badge.checkmark" }
                        if autoMin > 0 { return "clock.badge.fill" }
                        return "recordingtape"
                    }()
                    Label(title, systemImage: icon)
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
                .keyboardShortcut("t", modifiers: .command)

                Button {
                    let dir = engine.settings.recordingDirectoryURL
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                } label: {
                    Label("録音フォルダを開く", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            }
            .padding(10)
        }
    }

    private var radioTopControlBar: some View {
        UnifiedTopControlBar(
            title: engine.radioCurrentStationName.isEmpty ? engine.radioBand.displayName : engine.radioCurrentStationName,
            subtitle: engine.statusMessage,
            isReceiving: engine.radioIsPlaying,
            onToggleReceive: {
                if engine.radioIsPlaying {
                    audioEngine.stop()
                    engine.stopRadio()
                } else {
                    audioEngine.reset()
                    engine.tuneRadio(freqHz: engine.radioFrequencyHz, mode: engine.radioMode, band: engine.radioBand, stationName: engine.radioCurrentStationName)
                }
            },
            recordTitle: engine.radioIsRecording
                ? String(format: "停止 (%.1f MB)", Double(engine.radioRecordingBytes) / 1_048_576.0)
                : "録音 (\(engine.settings.radioRecordingFormat.rawValue.uppercased()))",
            isRecording: engine.radioIsRecording,
            recordDisabled: !engine.radioIsPlaying,
            recordHelp: "ラジオ録音の開始/停止 (⌘R)",
            onToggleRecord: {
                engine.toggleRadioRecording()
            },
            revealPath: engine.lastRecordedURL?.path,
            activeDeviceIndex: engine.activeDeviceIndex,
            activeDeviceIsBlogV4: engine.activeDeviceIsBlogV4,
            activeDeviceTooltip: engine.activeDeviceIndex.map { "SDR #\($0): \(engine.activeDeviceLabel)" } ?? "SDR 待機中",
            signalDbfs: engine.radioStatus.signalDbfs,
            snrDb: engine.radioStatus.snrDb,
            audioSupported: true,
            isAudioActive: !ui.isMuted,
            volume: $ui.volume,
            muteHelp: "ミュート切替 (⌘M)",
            onToggleMute: {
                ui.isMuted.toggle()
            },
            rfControl: {
                let targetKey = !engine.activeDeviceKey.isEmpty
                    ? engine.activeDeviceKey
                    : (!engine.settings.radioDeviceKey.isEmpty
                        ? engine.settings.radioDeviceKey
                        : (engine.devices.first?.selectionKey ?? ""))
                let label = !engine.activeDeviceLabel.isEmpty
                    ? engine.activeDeviceLabel
                    : (engine.devices.first(where: { $0.selectionKey == targetKey })?.displayLabel ?? "未接続")
                return TopBarRfControl(
                    deviceKey: targetKey,
                    deviceLabel: label,
                    refFreqHz: engine.radioFrequencyHz,
                    isRunning: engine.radioIsPlaying,
                    effectiveGainTenthDb: engine.activeEffectiveGainTenthDb,
                    profile: engine.settings.rfProfile(forKey: targetKey),
                    onUpdateProfile: { engine.updateRfProfile($0, forKey: targetKey) }
                )
            }()
        )
    }

    private var tunerDetail: some View {
        VStack(spacing: 0) {
            radioTopControlBar
            Divider()
            ScrollView {
                VStack(spacing: 14) {
                // Band & Demod selector
            HStack(spacing: 16) {
                Picker("バンド", selection: Binding(
                    get: { engine.radioBand },
                    set: { b in
                        let newFreq: UInt32
                        switch b {
                        case .fm: newFreq = 80_200_000
                        case .am: newFreq = 666_000
                        case .sw: newFreq = 6_055_000
                        }
                        if engine.radioIsPlaying {
                            engine.tuneRadio(freqHz: newFreq, mode: b.defaultMode, band: b)
                        } else {
                            engine.radioBand = b
                            engine.radioMode = b.defaultMode
                            engine.radioFrequencyHz = newFreq
                        }
                    }
                )) {
                    ForEach(RadioBand.allCases) { b in
                        Text(b.displayName).tag(b)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)

                Picker("復調", selection: Binding(
                    get: { engine.radioMode },
                    set: { m in
                        if engine.radioIsPlaying {
                            engine.tuneRadio(freqHz: engine.radioFrequencyHz, mode: m, band: engine.radioBand, stationName: engine.radioCurrentStationName)
                        } else {
                            engine.radioMode = m
                        }
                    }
                )) {
                    ForEach(RadioMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 290)

                Spacer()
            }

            // Digital Frequency Display + Status badges
            VStack(spacing: 10) {
                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    Spacer()
                    if engine.radioBand == .am {
                        Text("\(engine.radioFrequencyHz / 1000)")
                            .font(.system(size: 62, weight: .light, design: .monospaced))
                        Text("kHz")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(format: "%.3f", Double(engine.radioFrequencyHz) / 1_000_000.0))
                            .font(.system(size: 62, weight: .light, design: .monospaced))
                        Text("MHz")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 12) {
                    Text(engine.radioCurrentStationName.isEmpty ? engine.radioBand.displayName : engine.radioCurrentStationName)
                        .font(.headline)

                    if engine.radioMode == .wfm {
                        Text(engine.radioStatus.stereoLocked ? "STEREO" : "MONO")
                            .font(.caption.bold())
                            .foregroundStyle(engine.radioStatus.stereoLocked ? .white : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(engine.radioStatus.stereoLocked ? Color.green : Color.secondary.opacity(0.2), in: Capsule())
                    }

                    Text(String(format: "RF %+5.1f dBFS  SNR %4.1f dB", engine.radioStatus.signalDbfs, engine.radioStatus.snrDb))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 184, alignment: .leading)
                }

                // Direct frequency input + step buttons
                HStack(spacing: 6) {
                    ForEach(stepButtons(negative: true), id: \.label) { btn in
                        Button(btn.label) { stepFreq(btn.deltaHz) }
                            .controlSize(.small)
                    }
                    TextField("", text: $ui.freqInputText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .multilineTextAlignment(.center)
                        .onSubmit { applyFreqInput() }
                    Button("移動") { applyFreqInput() }
                        .controlSize(.small)
                    ForEach(stepButtons(negative: false), id: \.label) { btn in
                        Button(btn.label) { stepFreq(btn.deltaHz) }
                            .controlSize(.small)
                    }
                }

                // Band tuning slider + frequency scale guide
                VStack(spacing: 2) {
                    Slider(
                        value: Binding(
                            get: { Double(engine.radioFrequencyHz) },
                            set: { newVal in
                                let step: Double = engine.radioBand == .fm ? 100_000 : (engine.radioBand == .am ? 9_000 : 5_000)
                                let snapped = UInt32((newVal / step).rounded() * step)
                                if engine.radioIsPlaying {
                                    engine.tuneRadio(freqHz: snapped, mode: engine.radioMode, band: engine.radioBand)
                                } else {
                                    engine.radioFrequencyHz = snapped
                                }
                            }
                        ),
                        in: Double(engine.radioBand.minFreqHz)...Double(engine.radioBand.maxFreqHz)
                    )
                    FrequencyScaleBar(
                        ticks: FrequencyScaleGenerator.radioTicks(for: engine.radioBand),
                        minHz: Double(engine.radioBand.minFreqHz),
                        maxHz: Double(engine.radioBand.maxFreqHz),
                        unitSuffix: engine.radioBand == .am ? "kHz" : "MHz",
                        onSelectFreq: { snapped in
                            if engine.radioIsPlaying {
                                engine.tuneRadio(freqHz: snapped, mode: engine.radioMode, band: engine.radioBand)
                            } else {
                                engine.radioFrequencyHz = snapped
                            }
                        }
                    )
                }
            }
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

            // Program Info Card (opt-in radiko XML)
            radioProgramXmlCard

            // Live 256-bin RF Spectrum Histogram + Waterfall
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("RF 表示（±128 kHz）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Picker("表示", selection: $engine.radioDisplayMode) {
                        ForEach(RfDisplayMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 230)
                    .controlSize(.small)
                    Button("CLEAR") { engine.clearRadioWaterfall() }
                        .controlSize(.small)
                        .disabled(engine.radioWaterfallImage == nil)
                    if engine.radioMode == .wfm {
                        Toggle("ステレオ復調", isOn: Binding(
                            get: { engine.settings.radioStereoEnabled },
                            set: { val in
                                var s = engine.settings
                                s.radioStereoEnabled = val
                                engine.applySettings(s)
                            }
                        ))
                        .controlSize(.small)
                    } else {
                        Picker("帯域幅", selection: Binding(
                            get: { engine.radioBandwidthHz },
                            set: { bw in
                                engine.radioBandwidthHz = bw
                                if engine.radioIsPlaying {
                                    engine.tuneRadio(freqHz: engine.radioFrequencyHz, mode: engine.radioMode, band: engine.radioBand, stationName: engine.radioCurrentStationName)
                                }
                            }
                        )) {
                            Text("3 kHz").tag(Float(3000))
                            Text("4.5 kHz").tag(Float(4500))
                            Text("6 kHz").tag(Float(6000))
                            Text("9 kHz").tag(Float(9000))
                        }
                        .frame(width: 140)
                        .controlSize(.small)
                    }
                }

                RfStackedAnalyzerView(
                    displayMode: engine.radioDisplayMode,
                    bins: engine.radioSpectrum,
                    waterfallImage: engine.radioWaterfallImage,
                    displayCenterHz: engine.radioFrequencyHz,
                    tunedFreqHz: engine.radioFrequencyHz,
                    spanHz: 256_000
                ) { clickedHz in
                    let step: Double = engine.radioBand == .fm ? 100_000 : (engine.radioBand == .am ? 9_000 : 5_000)
                    let snapped = UInt32(max(100_000, min(1_100_000_000, (Double(clickedHz) / step).rounded() * step)))
                    if engine.radioIsPlaying {
                        engine.tuneRadio(freqHz: snapped, mode: engine.radioMode, band: engine.radioBand)
                    } else {
                        engine.radioFrequencyHz = snapped
                    }
                }
            }

            // Hardware notice for AM/SW (< 22 MHz)
            if engine.radioFrequencyHz < 22_000_000 {
                if engine.activeDeviceIsBlogV4 {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("RTL-SDR Blog V4 検出：内蔵HFアップコンバータで 500 kHz〜1.76 GHz を直接受信中（ダイレクトサンプリング不要）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                } else if engine.settings.radioUpconverterOffsetHz == 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.orange)
                        Text("FC0013 チューナーの通常帯域外（22 MHz 未満）です。ダイレクトサンプリング（\(engine.settings.radioDirectSamplingMode == 0 ? "OFF" : (engine.settings.radioDirectSamplingMode == 1 ? "I-ADC" : "Q-ADC"))）で受信を試みています。ローカル AM 局は「FM / ワイドFM」(90–95 MHz) の利用がおすすめです。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            }
            .padding(20)
        }
        }
    }

    private var radioProgramXmlCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("番組情報取得 (radiko XML)", isOn: Binding(
                    get: { engine.settings.radioProgramXmlEnabled },
                    set: { engine.setRadioProgramXmlEnabled($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.callout.weight(.medium))

                if engine.settings.radioProgramXmlEnabled {
                    Picker("エリア", selection: Binding(
                        get: { engine.settings.radioProgramAreaId },
                        set: { engine.setRadioProgramAreaId($0) }
                    )) {
                        ForEach(RadikoArea.all) { area in
                            Text(area.name).tag(area.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .controlSize(.small)

                    if engine.settings.radioProgramAreaId == "auto" && !engine.radioResolvedAreaId.isEmpty {
                        Text(engine.radioResolvedAreaId)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }

                    Spacer()

                    if engine.radioXmlLoading {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Button {
                        engine.refreshRadioProgramXml(force: true)
                    } label: {
                        Label("更新", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(engine.radioXmlLoading)

                    Button {
                        ui.showRadioProgramSheet = true
                    } label: {
                        Label("番組表", systemImage: "list.bullet.rectangle")
                    }
                    .controlSize(.small)
                    .disabled(engine.radioGuidesByStationId.isEmpty && !engine.radioXmlLoading)
                } else {
                    Spacer()
                }
            }

            if !engine.settings.radioProgramXmlEnabled {
                Text("オンにすると radiko 公開XMLから現在放送中の番組名・出演者・番組表を取得します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let err = engine.radioXmlError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("再試行") {
                        engine.refreshRadioProgramXml(force: true)
                    }
                    .controlSize(.small)
                }
            } else if let guide = engine.currentRadioGuide() {
                if let prog = guide.currentProgram(at: ui.nowTick) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("ON AIR")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.red, in: Capsule())
                            Text(guide.stationName)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            Text(prog.timeRangeString)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        Text(prog.title)
                            .font(.callout.bold())
                            .lineLimit(2)
                        if !prog.performer.isEmpty {
                            Text("出演: \(prog.performer)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !prog.description.isEmpty {
                            Text(prog.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                } else {
                    Text("\(guide.stationName): 現在放送中の番組が見つかりませんでした。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let next = guide.nextProgram(at: ui.nowTick) {
                    HStack(spacing: 6) {
                        Text("次:")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                        Text(next.timeRangeString)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(next.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } else if engine.radioXmlLoading {
                Text("radiko XML を取得中...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !engine.radioGuidesByStationId.isEmpty {
                HStack(spacing: 8) {
                    Text("この周波数に対応する局が選択エリアのXMLに見つかりません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("エリア番組表を見る") {
                        ui.showRadioProgramSheet = true
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private struct FreqStep {
        let label: String
        let deltaHz: Int64
    }

    private func stepButtons(negative: Bool) -> [FreqStep] {
        let sign: Int64 = negative ? -1 : 1
        let prefix = negative ? "-" : "+"
        if engine.radioBand == .fm {
            return [
                FreqStep(label: "\(prefix)100k", deltaHz: sign * 100_000),
                FreqStep(label: "\(prefix)10k", deltaHz: sign * 10_000),
            ]
        } else if engine.radioBand == .am {
            return [
                FreqStep(label: "\(prefix)9k", deltaHz: sign * 9_000),
                FreqStep(label: "\(prefix)1k", deltaHz: sign * 1_000),
            ]
        } else {
            return [
                FreqStep(label: "\(prefix)5k", deltaHz: sign * 5_000),
                FreqStep(label: "\(prefix)1k", deltaHz: sign * 1_000),
            ]
        }
    }

    private func stepFreq(_ delta: Int64) {
        let next = Int64(engine.radioFrequencyHz) + delta
        let clamped = UInt32(max(100_000, min(1_100_000_000, next)))
        if engine.radioIsPlaying {
            engine.tuneRadio(freqHz: clamped, mode: engine.radioMode, band: engine.radioBand)
        } else {
            engine.radioFrequencyHz = clamped
        }
    }

    private func applyFreqInput() {
        let trimmed = ui.freqInputText.trimmingCharacters(in: .whitespaces)
        guard let v = Double(trimmed) else { return }
        let hz: UInt32 = (engine.radioBand == .am) ? UInt32(max(100, v * 1000.0)) : UInt32(max(100_000, v * 1_000_000.0))
        engine.tuneRadio(freqHz: hz, mode: engine.radioMode, band: engine.radioBand)
    }
}
