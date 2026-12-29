import AppKit
import SDRMasterCore
import SwiftUI

private final class OtherModesUIState: ObservableObject {
    @Published var selectedRegion: String = "関東"
    @Published var selectedAirport: String = "羽田空港 (RJTT)"
    @Published var selectedTokushoGroup: TokushoGroup = .leisureSimplex
    @Published var selectedLcrGroup: LcrGroup = .band146
    @Published var selectedDcrGroup: DcrGroup = .terrestrialBase
    @Published var selectedPoliceBandId: String = RfMonitorBandPreset.policeDigitalBands[0].id
    @Published var selectedFireBandId: String = RfMonitorBandPreset.fireDigitalBands[0].id
    @Published var selectedRailDigitalBandId: String = RfMonitorBandPreset.railDigitalBands[0].id
    @Published var selectedRailAnalogBandId: String = RfMonitorBandPreset.railAnalogBands[0].id
    @Published var freqText: String = "118.1000"
    @Published var showAddMemory: Bool = false
    @Published var newRole: String = ""
    @Published var newAirport: String = ""
    @Published var newRegion: String = ""
    @Published var newIsMilitary: Bool = false
}

struct OtherModesView: View {
    @ObservedObject var dataEngine: DataDecoderEngine
    let audioEngine: AudioOutputEngine
    @StateObject private var ui = OtherModesUIState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch dataEngine.selectedMode {
            case .airband:
                airbandSection
            case .tokusho:
                tokushoSection
            case .marine:
                marineSection
            case .lcr:
                lcrSection
            case .dcr:
                dcrSection
            case .policeDigital:
                digitalBandSection(
                    bands: RfMonitorBandPreset.policeDigitalBands,
                    selectedId: $ui.selectedPoliceBandId,
                    subtitle: "暗号化デジタル無線帯（復調・音声出力なし）"
                )
            case .fireDigital:
                digitalBandSection(
                    bands: RfMonitorBandPreset.fireDigitalBands,
                    selectedId: $ui.selectedFireBandId,
                    subtitle: "消防・救急デジタル 260 MHz 帯（復調・音声出力なし）"
                )
            case .railDigital:
                digitalBandSection(
                    bands: RfMonitorBandPreset.railDigitalBands,
                    selectedId: $ui.selectedRailDigitalBandId,
                    subtitle: "JR・私鉄デジタル列車無線帯（復調・音声出力なし）"
                )
            case .railAnalog:
                railAnalogSection
            default:
                EmptyView()
            }

            sharedReceiverCard
            sharedWaterfallBox
        }
        .onAppear {
            syncSelectionFromPresets()
            syncFreqText()
        }
        .onChange(of: dataEngine.selectedMode) { _, _ in
            syncFreqText()
        }
        .onChange(of: dataEngine.airbandFreqHz) { _, _ in
            if dataEngine.selectedMode == .airband { syncFreqText() }
        }
        .onChange(of: dataEngine.tokushoFreqHz) { _, _ in
            if dataEngine.selectedMode == .tokusho { syncFreqText() }
        }
        .onChange(of: dataEngine.marineFreqHz) { _, _ in
            if dataEngine.selectedMode == .marine { syncFreqText() }
        }
        .onChange(of: dataEngine.lcrFreqHz) { _, _ in
            if dataEngine.selectedMode == .lcr { syncFreqText() }
        }
        .onChange(of: dataEngine.dcrFreqHz) { _, _ in
            if dataEngine.selectedMode == .dcr { syncFreqText() }
        }
        .onChange(of: dataEngine.policeDigitalFreqHz) { _, _ in
            if dataEngine.selectedMode == .policeDigital { syncFreqText() }
        }
        .onChange(of: dataEngine.fireDigitalFreqHz) { _, _ in
            if dataEngine.selectedMode == .fireDigital { syncFreqText() }
        }
        .onChange(of: dataEngine.railDigitalFreqHz) { _, _ in
            if dataEngine.selectedMode == .railDigital { syncFreqText() }
        }
        .onChange(of: dataEngine.railAnalogFreqHz) { _, _ in
            if dataEngine.selectedMode == .railAnalog { syncFreqText() }
        }
    }

    // MARK: - Helpers

    private var regions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for p in dataEngine.airbandPresets {
            if seen.insert(p.region).inserted {
                result.append(p.region)
            }
        }
        return result
    }

    private var airportsInSelectedRegion: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for p in dataEngine.airbandPresets where p.region == ui.selectedRegion {
            if seen.insert(p.airport).inserted {
                result.append(p.airport)
            }
        }
        return result
    }

    private var channelsInSelectedAirport: [AirbandChannelPreset] {
        dataEngine.airbandPresets.filter {
            $0.region == ui.selectedRegion && $0.airport == ui.selectedAirport
        }
    }

    private func syncSelectionFromPresets() {
        let allRegions = regions
        if !allRegions.contains(ui.selectedRegion), let first = allRegions.first {
            ui.selectedRegion = first
        }
        let airports = airportsInSelectedRegion
        if !airports.contains(ui.selectedAirport), let first = airports.first {
            ui.selectedAirport = first
        }
    }

    private func formatFreqValue(_ freqHz: UInt32) -> String {
        switch dataEngine.selectedMode {
        case .lcr:
            return String(format: "%.6f", Double(freqHz) / 1_000_000.0)
        case .dcr:
            return String(format: "%.5f", Double(freqHz) / 1_000_000.0)
        default:
            return String(format: "%.4f", Double(freqHz) / 1_000_000.0)
        }
    }

    private func syncFreqText() {
        ui.freqText = formatFreqValue(dataEngine.currentUtilFreqHz)
    }

    private func ensureAudioReady() {
        guard !dataEngine.selectedMode.isDigitalMonitorOnly else { return }
        if !dataEngine.monitorAudioEnabled {
            audioEngine.reset()
            dataEngine.setMonitorAudio(true)
        }
    }

    private func tuneOrStart(freqHz: UInt32, mod: CwRxMode) {
        let clamped = max(100_000, min(1_700_000_000, freqHz))
        ui.freqText = formatFreqValue(clamped)
        if dataEngine.isRunning && dataEngine.selectedMode.isUtilRadio {
            dataEngine.retuneUtilFrequency(clamped, mod: mod)
        } else {
            switch dataEngine.selectedMode {
            case .tokusho:
                dataEngine.tokushoFreqHz = clamped
            case .marine:
                dataEngine.marineFreqHz = clamped
            case .lcr:
                dataEngine.lcrFreqHz = clamped
            case .dcr:
                dataEngine.dcrFreqHz = clamped
            case .policeDigital:
                dataEngine.policeDigitalFreqHz = clamped
            case .fireDigital:
                dataEngine.fireDigitalFreqHz = clamped
            case .railDigital:
                dataEngine.railDigitalFreqHz = clamped
            case .railAnalog:
                dataEngine.railAnalogFreqHz = clamped
            default:
                dataEngine.airbandFreqHz = clamped
                dataEngine.airbandMod = (mod == .nfm) ? .nfm : .am
            }
            ensureAudioReady()
            dataEngine.start(mode: dataEngine.selectedMode)
        }
    }

    private func applyFreq(_ freqHz: UInt32) {
        let clamped = max(100_000, min(1_700_000_000, freqHz))
        ui.freqText = formatFreqValue(clamped)
        dataEngine.retuneUtilFrequency(clamped, mod: dataEngine.currentUtilMod)
    }

    private func formatStep(_ hz: Int64) -> String {
        if hz == 6_250 { return "6.25k" }
        if hz == 62_500 { return "62.5k" }
        if hz == 8_330 { return "8.33k" }
        if hz == 83_300 { return "83.3k" }
        if hz >= 1000 {
            if hz % 1000 == 0 {
                return "\(hz / 1000)k"
            }
            return String(format: "%.1fk", Double(hz) / 1000.0)
        }
        return "\(hz)"
    }

    // MARK: - Airband / Military Section

    private var airbandSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("地域", selection: Binding(
                    get: { ui.selectedRegion },
                    set: { region in
                        ui.selectedRegion = region
                        if let first = dataEngine.airbandPresets.first(where: { $0.region == region })?.airport {
                            ui.selectedAirport = first
                        }
                    }
                )) {
                    ForEach(regions, id: \.self) { r in
                        Text(r).tag(r)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 210)

                Picker("空港・基地", selection: $ui.selectedAirport) {
                    ForEach(airportsInSelectedRegion, id: \.self) { a in
                        Text(a).tag(a)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 260)

                Spacer()

                if dataEngine.utilScanActive {
                    Button {
                        dataEngine.stopUtilScan()
                    } label: {
                        Label("スキャン停止", systemImage: "stop.circle.fill")
                    }
                    .controlSize(.small)
                    .tint(.red)
                } else {
                    Button {
                        let list = channelsInSelectedAirport.map {
                            (label: "\($0.airport) \($0.role)", freqHz: $0.freqHz, mod: $0.rxMode)
                        }
                        ensureAudioReady()
                        dataEngine.startUtilScan(channels: list)
                    } label: {
                        Label("空港スキャン", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .controlSize(.small)
                    .disabled(channelsInSelectedAirport.isEmpty)
                }

                Button {
                    if !ui.showAddMemory {
                        ui.newRegion = ui.selectedRegion
                        ui.newAirport = ui.selectedAirport
                        ui.newRole = ""
                        ui.newIsMilitary = ui.selectedRegion.contains("ミリタリー") || dataEngine.airbandFreqHz >= 225_000_000
                    }
                    ui.showAddMemory.toggle()
                } label: {
                    Label("メモリー追加", systemImage: "plus")
                }
                .controlSize(.small)

                Button {
                    let url = AirbandPresetStore.fileURL
                    _ = AirbandPresetStore.load()
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("設定編集", systemImage: "square.and.pencil")
                }
                .controlSize(.small)
                .help("airband_presets.json を開いてプリセットを編集")

                Button {
                    dataEngine.reloadAirbandPresets()
                    syncSelectionFromPresets()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("airband_presets.json を再読込")

                Button("初期値") {
                    dataEngine.resetAirbandPresetsToDefault()
                    syncSelectionFromPresets()
                }
                .controlSize(.small)
                .help("airband_presets.json をデフォルト構成にリセット")
            }

            if ui.showAddMemory {
                HStack(spacing: 8) {
                    TextField("地域", text: $ui.newRegion)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                    TextField("空港・基地名", text: $ui.newAirport)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 165)
                    TextField("種別 (例: TWR / APP)", text: $ui.newRole)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 145)
                    Text(String(format: "%.3f MHz (%@)", Double(dataEngine.airbandFreqHz) / 1_000_000.0, dataEngine.airbandMod.displayName))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Toggle("MIL", isOn: $ui.newIsMilitary)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Spacer()
                    Button("保存") {
                        let region = ui.newRegion.trimmingCharacters(in: .whitespaces)
                        let airport = ui.newAirport.trimmingCharacters(in: .whitespaces)
                        let role = ui.newRole.trimmingCharacters(in: .whitespaces)
                        guard !region.isEmpty, !airport.isEmpty else { return }
                        let preset = AirbandChannelPreset(
                            id: "custom-\(UUID().uuidString.prefix(8))",
                            region: region,
                            airport: airport,
                            role: role.isEmpty ? "MEM" : role,
                            freqHz: dataEngine.airbandFreqHz,
                            modulation: dataEngine.airbandMod == .nfm ? "nfm" : "am",
                            isMilitary: ui.newIsMilitary
                        )
                        dataEngine.addAirbandPreset(preset)
                        ui.selectedRegion = region
                        ui.selectedAirport = airport
                        ui.showAddMemory = false
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    Button("閉じる") { ui.showAddMemory = false }
                        .controlSize(.small)
                }
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(ui.selectedAirport) — プリセット (\(channelsInSelectedAirport.count) ch)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if dataEngine.utilScanActive {
                            Text("スキャン中: \(dataEngine.utilScanLabel)")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                        }
                    }

                    if channelsInSelectedAirport.isEmpty {
                        Text("プリセットがありません。「メモリー追加」または「設定編集」から登録できます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 8)], spacing: 6) {
                            ForEach(channelsInSelectedAirport) { p in
                                let isSelected = dataEngine.airbandFreqHz == p.freqHz
                                HStack(spacing: 6) {
                                    Button {
                                        tuneOrStart(freqHz: p.freqHz, mod: p.rxMode)
                                    } label: {
                                        HStack(spacing: 6) {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(p.role)
                                                    .font(.caption.bold())
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(p.freqMHzString + " MHz")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if p.isMilitary {
                                                Text("MIL")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 1)
                                                    .background(Color.orange, in: Capsule())
                                            }
                                            Text(p.rxMode.displayName)
                                                .font(.system(size: 9, weight: .semibold))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color.secondary.opacity(0.18), in: Capsule())
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .frame(maxWidth: .infinity)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 6)
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        dataEngine.removeAirbandPreset(id: p.id)
                                        syncSelectionFromPresets()
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("このメモリーを削除")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tokusho (特定小電力) Section

    private var tokushoSection: some View {
        let channels = TokushoChannel.channels(for: ui.selectedTokushoGroup)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("グループ", selection: $ui.selectedTokushoGroup) {
                    ForEach(TokushoGroup.allCases) { g in
                        Text(g.displayName).tag(g)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 260)

                Text("ARIB STD-T67 · 12.5 kHz NFM")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if dataEngine.utilScanActive {
                    Button {
                        dataEngine.stopUtilScan()
                    } label: {
                        Label("スキャン停止", systemImage: "stop.circle.fill")
                    }
                    .controlSize(.small)
                    .tint(.red)
                } else {
                    Button {
                        let list = channels.map {
                            (label: "特小 \($0.label) (\($0.freqMHzString) MHz)", freqHz: $0.freqHz, mod: CwRxMode.nfm)
                        }
                        ensureAudioReady()
                        dataEngine.startUtilScan(channels: list)
                    } label: {
                        Label("グループスキャン", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .controlSize(.small)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(ui.selectedTokushoGroup.displayName)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if dataEngine.utilScanActive {
                            Text("スキャン中: \(dataEngine.utilScanLabel)")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 6)], spacing: 6) {
                        ForEach(channels) { ch in
                            let isSelected = dataEngine.tokushoFreqHz == ch.freqHz
                            Button {
                                tuneOrStart(freqHz: ch.freqHz, mod: .nfm)
                            } label: {
                                VStack(spacing: 1) {
                                    Text(ch.label)
                                        .font(.caption.bold())
                                        .foregroundStyle(.primary)
                                    Text(ch.freqMHzString)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Marine VHF Section

    private var marineSection: some View {
        let channels = MarineVhfChannel.defaultChannels
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    tuneOrStart(freqHz: 156_800_000, mod: .nfm)
                } label: {
                    Label("Ch 16 (遭難・呼出)", systemImage: "exclamationmark.bubble.fill")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Text("国際VHF · 25 kHz NFM")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if dataEngine.utilScanActive {
                    Button {
                        dataEngine.stopUtilScan()
                    } label: {
                        Label("スキャン停止", systemImage: "stop.circle.fill")
                    }
                    .controlSize(.small)
                    .tint(.red)
                } else {
                    Button {
                        let list = channels.map {
                            (label: "Ch \($0.channel) \($0.label)", freqHz: $0.freqHz, mod: CwRxMode.nfm)
                        }
                        ensureAudioReady()
                        dataEngine.startUtilScan(channels: list)
                    } label: {
                        Label("全chスキャン", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .controlSize(.small)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("国際VHF チャンネル一覧 (\(channels.count) ch)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if dataEngine.utilScanActive {
                            Text("スキャン中: \(dataEngine.utilScanLabel)")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
                        ForEach(channels) { ch in
                            let isSelected = dataEngine.marineFreqHz == ch.freqHz
                            Button {
                                tuneOrStart(freqHz: ch.freqHz, mod: .nfm)
                            } label: {
                                HStack(spacing: 6) {
                                    Text("Ch \(ch.channel)")
                                        .font(.caption.monospacedDigit().bold())
                                        .foregroundStyle(ch.channel == "16" ? .red : .primary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(ch.label)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(ch.freqMHzString + " MHz")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - LCR (デジタル小電力コミュニティ無線) Section

    private var lcrSection: some View {
        let channels = LcrChannel.channels(for: ui.selectedLcrGroup)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("グループ", selection: $ui.selectedLcrGroup) {
                    ForEach(LcrGroup.allCases) { g in
                        Text(g.displayName).tag(g)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 250)

                Button {
                    ui.selectedLcrGroup = .band146
                    tuneOrStart(freqHz: 146_984_375, mod: .nfm)
                } label: {
                    Label("ch18 呼出 (146.984375)", systemImage: "dot.radiowaves.left.and.right")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Text("ARIB STD-T99 · 6.25 kHz · デジタル RF モニタ")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(ui.selectedLcrGroup.displayName) — \(channels.count) ch")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 6)], spacing: 6) {
                        ForEach(channels) { ch in
                            let isSelected = dataEngine.lcrFreqHz == ch.freqHz
                            Button {
                                tuneOrStart(freqHz: ch.freqHz, mod: .nfm)
                            } label: {
                                VStack(spacing: 1) {
                                    Text(ch.label)
                                        .font(.caption.bold())
                                        .foregroundStyle(ch.number == 18 ? .orange : .primary)
                                    Text(ch.freqMHzString)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - DCR (デジタル簡易無線 登録局) Section

    private var dcrSection: some View {
        let channels = DcrChannel.channels(for: ui.selectedDcrGroup)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("グループ", selection: $ui.selectedDcrGroup) {
                    ForEach(DcrGroup.allCases) { g in
                        Text(g.displayName).tag(g)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 260)

                Button {
                    ui.selectedDcrGroup = .terrestrialBase
                    tuneOrStart(freqHz: 351_287_500, mod: .nfm)
                } label: {
                    Label("ch15 呼出 (351.28750)", systemImage: "dot.radiowaves.left.and.right")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Text("ARIB STD-T98 · 6.25 kHz · 登録局 97ch · 4FSK")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(ui.selectedDcrGroup.displayName) — \(channels.count) ch")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 6)], spacing: 6) {
                        ForEach(channels) { ch in
                            let isSelected = dataEngine.dcrFreqHz == ch.freqHz
                            Button {
                                tuneOrStart(freqHz: ch.freqHz, mod: .nfm)
                            } label: {
                                VStack(spacing: 1) {
                                    Text(ch.displayLabel)
                                        .font(.caption.bold())
                                        .foregroundStyle(ch.label == "ch15" ? .orange : .primary)
                                        .lineLimit(1)
                                    Text(ch.freqMHzString)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            dcrDecoderPanel
        }
    }

    private var dcrDecoderPanel: some View {
        let st = dataEngine.dcrState
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(st.locked ? "SYNC LOCK" : "待機")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(st.locked ? Color.blue : Color.secondary, in: Capsule())

                if st.mbeAvailable {
                    Text("音声復号: libmbe 有効 (\(st.mbeVersion))")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green, in: Capsule())
                        .help("読込済み: \(st.mbePath)（秘話なし通話のみ音声合成）")
                } else {
                    Text("メタデータのみ (libmbe 未導入)")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                        .help("秘話なし音声の再生には外部 libmbe.dylib を ~/Library/Application Support/SDR-Master/lib/ または /opt/homebrew/lib/ に配置してください。")
                }

                Spacer()

                Button("libmbe 再検出") {
                    dataEngine.reloadMbeLibrary()
                }
                .controlSize(.small)

                Button("保存") {
                    dataEngine.saveDcrLog()
                }
                .controlSize(.small)
                .disabled(dataEngine.dcrEvents.isEmpty)

                Button("CLEAR") {
                    dataEngine.clearDcrLog()
                }
                .controlSize(.small)
                .disabled(dataEngine.dcrEvents.isEmpty && st.framesSynced == 0)
            }

            GroupBox("DCR (ARIB STD-T98) デコード情報") {
                HStack(spacing: 14) {
                    dcrStatPill("UC", st.userCodeLabel)
                    dcrStatPill(
                        "秘話",
                        st.cipherLabel,
                        accent: st.framesSynced == 0 ? nil : (st.isEncrypted ? .orange : .green)
                    )
                    dcrStatPill("種別", st.callTypeLabel)
                    dcrStatPill("SRC", st.srcId == 0 ? "-" : "\(st.srcId)")
                    dcrStatPill("DST", st.dstId == 0 ? "-" : "\(st.dstId)")
                    Spacer()
                    dcrStatPill("SYNC", "\(st.framesSynced)")
                    dcrStatPill("SACCH", "\(st.sacchOk)")
                    dcrStatPill("VCH", "\(st.voiceFrames)")
                }
                .padding(.vertical, 2)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    Text("DCR メタデータログ (\(dataEngine.dcrEvents.count) 件)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    if dataEngine.dcrEvents.isEmpty {
                        Text("DCR 4FSK フレームを受信すると UC・秘話有無・通話イベントを表示します。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(dataEngine.dcrEvents.prefix(50)) { ev in
                                    HStack(spacing: 8) {
                                        Text(ev.timeString)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text(String(format: "%.5f", Double(ev.freqHz) / 1_000_000.0))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text(ev.isEncrypted ? "秘話ON" : "平文")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(ev.isEncrypted ? Color.orange : Color.green, in: Capsule())
                                        Text(ev.summary)
                                            .font(.caption.monospaced())
                                            .lineLimit(1)
                                        Spacer()
                                        Text(String(format: "%+.0f dB", ev.rssiDbfs))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 120)
                    }
                }
            }
        }
    }

    private func dcrStatPill(_ title: String, _ value: String, accent: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit().bold())
                .foregroundStyle(accent ?? .primary)
        }
    }

    // MARK: - Digital Band RF Monitor (警察デジタル / 消防デジタル / 鉄道デジタル)

    private func digitalBandSection(
        bands: [RfMonitorBandPreset],
        selectedId: Binding<String>,
        subtitle: String
    ) -> some View {
        let activeBand = bands.first(where: { $0.id == selectedId.wrappedValue }) ?? bands[0]
        let clampedFreq = min(max(Double(dataEngine.currentUtilFreqHz), Double(activeBand.minFreqHz)), Double(activeBand.maxFreqHz))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("帯域", selection: Binding(
                    get: { activeBand.id },
                    set: { newId in
                        selectedId.wrappedValue = newId
                        if let b = bands.first(where: { $0.id == newId }) {
                            tuneOrStart(freqHz: b.centerFreqHz, mod: .nfm)
                        }
                    }
                )) {
                    ForEach(bands) { b in
                        Text(b.label).tag(b.id)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 300)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 6)], spacing: 6) {
                        ForEach(bands) { b in
                            let isSelected = (b.id == activeBand.id)
                            Button {
                                selectedId.wrappedValue = b.id
                                tuneOrStart(freqHz: b.centerFreqHz, mod: .nfm)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(b.label)
                                        .font(.caption.bold())
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(b.detail)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(spacing: 2) {
                        Slider(
                            value: Binding(
                                get: { clampedFreq },
                                set: { v in
                                    let snap = Double(max(1_000, activeBand.stepHz))
                                    let f = UInt32((v / snap).rounded() * snap)
                                    applyFreq(f)
                                }
                            ),
                            in: Double(activeBand.minFreqHz)...Double(activeBand.maxFreqHz)
                        )
                        FrequencyScaleBar(
                            ticks: FrequencyScaleGenerator.bandTicks(
                                minHz: Double(activeBand.minFreqHz),
                                maxHz: Double(activeBand.maxFreqHz),
                                unit: .mhz
                            ),
                            minHz: Double(activeBand.minFreqHz),
                            maxHz: Double(activeBand.maxFreqHz),
                            unitSuffix: "MHz",
                            homeFreqHz: Double(activeBand.centerFreqHz),
                            onSelectFreq: { f in applyFreq(f) }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Rail Analog (鉄道アナログ NFM) Section

    private var railAnalogSection: some View {
        let bands = RfMonitorBandPreset.railAnalogBands
        let activeBand = bands.first(where: { $0.id == ui.selectedRailAnalogBandId }) ?? bands[0]
        let channels = RailAnalogChannel.defaultChannels
        let clampedFreq = min(max(Double(dataEngine.railAnalogFreqHz), Double(activeBand.minFreqHz)), Double(activeBand.maxFreqHz))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    ui.selectedRailAnalogBandId = bands[0].id
                    tuneOrStart(freqHz: 373_275_000, mod: .nfm)
                } label: {
                    Label("防護無線 (373.2750 MHz)", systemImage: "exclamationmark.triangle.fill")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Picker("帯域", selection: Binding(
                    get: { activeBand.id },
                    set: { newId in
                        ui.selectedRailAnalogBandId = newId
                        if let b = bands.first(where: { $0.id == newId }) {
                            tuneOrStart(freqHz: b.centerFreqHz, mod: .nfm)
                        }
                    }
                )) {
                    ForEach(bands) { b in
                        Text(b.label).tag(b.id)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 270)

                Spacer()

                if dataEngine.utilScanActive {
                    Button {
                        dataEngine.stopUtilScan()
                    } label: {
                        Label("スキャン停止", systemImage: "stop.circle.fill")
                    }
                    .controlSize(.small)
                    .tint(.red)
                } else {
                    Button {
                        let list = channels.map {
                            (label: "\($0.label) (\($0.freqMHzString) MHz)", freqHz: $0.freqHz, mod: CwRxMode.nfm)
                        }
                        ensureAudioReady()
                        dataEngine.startUtilScan(channels: list)
                    } label: {
                        Label("全chスキャン", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .controlSize(.small)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(spacing: 2) {
                        Slider(
                            value: Binding(
                                get: { clampedFreq },
                                set: { v in
                                    let snap = Double(max(1_000, activeBand.stepHz))
                                    let f = UInt32((v / snap).rounded() * snap)
                                    applyFreq(f)
                                }
                            ),
                            in: Double(activeBand.minFreqHz)...Double(activeBand.maxFreqHz)
                        )
                        FrequencyScaleBar(
                            ticks: FrequencyScaleGenerator.bandTicks(
                                minHz: Double(activeBand.minFreqHz),
                                maxHz: Double(activeBand.maxFreqHz),
                                unit: .mhz
                            ),
                            minHz: Double(activeBand.minFreqHz),
                            maxHz: Double(activeBand.maxFreqHz),
                            unitSuffix: "MHz",
                            homeFreqHz: Double(activeBand.centerFreqHz),
                            onSelectFreq: { f in applyFreq(f) }
                        )
                    }

                    HStack {
                        Text("代表チャンネル一覧 (\(channels.count) ch)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if dataEngine.utilScanActive {
                            Text("スキャン中: \(dataEngine.utilScanLabel)")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 6)], spacing: 6) {
                        ForEach(channels) { ch in
                            let isSelected = dataEngine.railAnalogFreqHz == ch.freqHz
                            Button {
                                tuneOrStart(freqHz: ch.freqHz, mod: .nfm)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(ch.category)
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(ch.category == "防護" ? .white : .primary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(ch.category == "防護" ? Color.red : Color.secondary.opacity(0.18), in: Capsule())
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(ch.label)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(ch.freqMHzString + " MHz")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Shared Receiver Card & Waterfall

    private var sharedReceiverCard: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Text("\(formatFreqValue(dataEngine.currentUtilFreqHz)) MHz")
                    .font(.system(size: 32, weight: .light, design: .monospaced))
                Spacer()
                if dataEngine.selectedMode == .airband {
                    Picker("復調", selection: Binding(
                        get: { dataEngine.airbandMod },
                        set: { mod in
                            dataEngine.retuneUtilFrequency(dataEngine.airbandFreqHz, mod: mod)
                        }
                    )) {
                        Text("AM").tag(CwRxMode.am)
                        Text("NFM").tag(CwRxMode.nfm)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                } else if dataEngine.selectedMode == .dcr {
                    Text("4FSK / STD-T98")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.teal.opacity(0.9), in: Capsule())
                } else if dataEngine.selectedMode.isDigitalMonitorOnly {
                    Text("RF モニタ (デジタル)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.purple.opacity(0.85), in: Capsule())
                } else {
                    Text("NFM")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
            }

            // Step buttons + direct frequency entry
            HStack(spacing: 5) {
                Text("ステップ")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                let is625Mode = dataEngine.selectedMode == .dcr || dataEngine.selectedMode.isDigitalMonitorOnly
                let stepChoices: [(label: String, hz: UInt32)] = is625Mode
                    ? [
                        ("6.25 kHz", 6_250),
                        ("12.5 kHz", 12_500),
                        ("25 kHz", 25_000),
                        ("100 kHz", 100_000),
                    ]
                    : [
                        ("8.33 kHz", 8_330),
                        ("12.5 kHz", 12_500),
                        ("25 kHz", 25_000),
                        ("100 kHz", 100_000),
                    ]
                ForEach(stepChoices, id: \.hz) { choice in
                    if dataEngine.utilStepHz == choice.hz {
                        Button(choice.label) { dataEngine.utilStepHz = choice.hz }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button(choice.label) { dataEngine.utilStepHz = choice.hz }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                    }
                }
                Spacer()
                let s1 = Int64(max(1_000, dataEngine.utilStepHz))
                let s10 = s1 * 10
                Button("-\(formatStep(s10))") {
                    applyFreq(UInt32(max(100_000, Int64(dataEngine.currentUtilFreqHz) - s10)))
                }
                .controlSize(.small)
                Button("-\(formatStep(s1))") {
                    applyFreq(UInt32(max(100_000, Int64(dataEngine.currentUtilFreqHz) - s1)))
                }
                .controlSize(.small)
                TextField("MHz", text: $ui.freqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 92)
                    .multilineTextAlignment(.center)
                    .onSubmit {
                        if let mhz = Double(ui.freqText), mhz >= 0.1 && mhz <= 1700 {
                            applyFreq(UInt32((mhz * 1_000_000.0).rounded()))
                        }
                    }
                Button("移動") {
                    if let mhz = Double(ui.freqText), mhz >= 0.1 && mhz <= 1700 {
                        applyFreq(UInt32((mhz * 1_000_000.0).rounded()))
                    }
                }
                .controlSize(.small)
                Button("+\(formatStep(s1))") {
                    applyFreq(UInt32(min(1_700_000_000, Int64(dataEngine.currentUtilFreqHz) + s1)))
                }
                .controlSize(.small)
                Button("+\(formatStep(s10))") {
                    applyFreq(UInt32(min(1_700_000_000, Int64(dataEngine.currentUtilFreqHz) + s10)))
                }
                .controlSize(.small)
            }

            // Squelch bar (analog voice) or RF / digital decoder notice
            if dataEngine.selectedMode == .dcr {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.teal)
                    Text("4FSK デジタル復号中（音声再生は外部 libmbe.dylib 導入時・秘話なし通話のみ）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "CH %+5.1f dBFS", dataEngine.utilChannelDbfs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 96, alignment: .trailing)
                }
            } else if dataEngine.selectedMode.isDigitalMonitorOnly {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.purple)
                    Text("デジタル方式のため音声出力なし（スペクトラム／ウォーターフォールで電波状況を観測）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "CH %+5.1f dBFS", dataEngine.utilChannelDbfs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 96, alignment: .trailing)
                }
            } else {
                HStack(spacing: 10) {
                    Text("スケルチ (SQL)")
                        .font(.caption.bold())
                    Slider(
                        value: Binding(
                            get: { Double(dataEngine.utilSquelchDbfs) },
                            set: { dataEngine.updateUtilSquelch(Float($0)) }
                        ),
                        in: -100...(-20)
                    )
                    .frame(maxWidth: 260)
                    Text(dataEngine.utilSquelchDbfs <= -99 ? "OFF" : String(format: "%.0f dBFS", dataEngine.utilSquelchDbfs))
                        .font(.caption2.monospacedDigit())
                        .frame(width: 64, alignment: .trailing)
                    Text(dataEngine.utilSquelchOpen ? "SQL OPEN" : "SQL CLOSED")
                        .font(.caption2.bold())
                        .foregroundStyle(dataEngine.utilSquelchOpen ? .white : .secondary)
                        .frame(width: 86)
                        .padding(.vertical, 3)
                        .background(dataEngine.utilSquelchOpen ? Color.green : Color.secondary.opacity(0.18), in: Capsule())
                    Spacer()
                    Text(String(format: "CH %+5.1f dBFS", dataEngine.utilChannelDbfs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 96, alignment: .trailing)
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var sharedWaterfallBox: some View {
        GroupBox {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text("RF 表示（クリックで周波数へ移動）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Picker("表示", selection: $dataEngine.rfDisplayMode) {
                        ForEach(RfDisplayMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 230)
                    .controlSize(.small)
                    Picker("レンジ", selection: $dataEngine.utilWaterfallSpanHz) {
                        Text("±12k").tag(Float(24_000))
                        Text("±25k").tag(Float(50_000))
                        Text("±50k").tag(Float(100_000))
                        Text("±100k").tag(Float(200_000))
                        Text("±128k").tag(Float(256_000))
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 265)
                    .controlSize(.small)
                    Button("PNG保存") { dataEngine.saveUtilWaterfallPNG() }
                        .controlSize(.small)
                        .disabled(dataEngine.utilWaterfallImage == nil)
                    Button("CLEAR") { dataEngine.clearUtilWaterfall() }
                        .controlSize(.small)
                        .disabled(dataEngine.utilWaterfallImage == nil)
                }

                RfStackedAnalyzerView(
                    displayMode: dataEngine.rfDisplayMode,
                    bins: dataEngine.spectrum,
                    waterfallImage: dataEngine.utilWaterfallImage,
                    displayCenterHz: dataEngine.currentUtilFreqHz,
                    tunedFreqHz: dataEngine.currentUtilFreqHz,
                    spanHz: dataEngine.utilWaterfallSpanHz
                ) { clickedHz in
                    let snap: Double
                    if dataEngine.selectedMode == .dcr || dataEngine.selectedMode.isDigitalMonitorOnly {
                        snap = 6_250
                    } else if dataEngine.selectedMode == .airband {
                        snap = 5_000
                    } else {
                        snap = 12_500
                    }
                    let snapped = UInt32((Double(clickedHz) / snap).rounded() * snap)
                    applyFreq(snapped)
                }
            }
        }
    }
}
