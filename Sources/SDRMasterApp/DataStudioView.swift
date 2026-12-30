import AppKit
import SDRMasterCore
import SwiftUI

private final class DataStudioUIState: ObservableObject {
    @Published var volume: Double = 0.8
    @Published var isMuted: Bool = false
    @Published var aprsFreqText: String = "144.660"
    @Published var dprsFreqText: String = "438.010"
    @Published var sondeFreqText: String = "403.000"
    @Published var ft8FreqText: String = "430.510"
    @Published var cwFreqText: String = "433.0000"
    @Published var qthGridText: String = ""
    @Published var adsbRadarRange: RadarRangeOption = .auto
    @Published var aisRadarRange: RadarRangeOption = .auto
    @Published var aprsRadarRange: RadarRangeOption = .auto
    @Published var dprsRadarRange: RadarRangeOption = .auto
    @Published var ft8RadarRange: RadarRangeOption = .auto
}

struct DataStudioView: View {
    @ObservedObject var engine: ReceiverEngine
    @ObservedObject var dataEngine: DataDecoderEngine
    let audioEngine: AudioOutputEngine
    let section: DataSection
    @StateObject private var ui = DataStudioUIState()

    var body: some View {
        FixedSidebarSplitView {
            modeSidebar
        } detail: {
            VStack(spacing: 0) {
                topControlBar
                Divider()
                ScrollView {
                    VStack(spacing: 14) {
                        modeContent
                        hardwareAdvisoryBanner
                    }
                    .padding(16)
                }
            }
        }
        .onAppear {
            audioEngine.volume = Float(ui.volume)
            audioEngine.isMuted = ui.isMuted
            ui.aprsFreqText = String(format: "%.3f", Double(dataEngine.aprsFreqHz) / 1_000_000.0)
            ui.dprsFreqText = String(format: "%.3f", Double(dataEngine.dprsFreqHz) / 1_000_000.0)
            ui.sondeFreqText = String(format: "%.3f", Double(dataEngine.sondeFreqHz) / 1_000_000.0)
            ui.ft8FreqText = String(format: "%.3f", Double(dataEngine.ft8FreqHz) / 1_000_000.0)
            ui.cwFreqText = String(format: "%.3f", Double(dataEngine.cwFreqHz) / 1_000_000.0)
            ui.qthGridText = engine.settings.stationGridLocator
        }
        .onChange(of: engine.settings.stationGridLocator) { _, newGrid in
            if ui.qthGridText != newGrid {
                ui.qthGridText = newGrid
            }
        }
        .onChange(of: ui.volume) { _, v in audioEngine.volume = Float(v) }
        .onChange(of: ui.isMuted) { _, m in audioEngine.isMuted = m }
    }

    private var sidebarModes: [DataMode] {
        switch section {
        case .data: return DataMode.dataCases
        case .amateur: return DataMode.amateurCases
        case .other: return DataMode.otherCases
        }
    }

    private var sectionHeaderTitle: String {
        switch section {
        case .data: return "データ受信"
        case .amateur: return "アマチュア無線"
        case .other: return "その他"
        }
    }

    private var sectionHeaderIcon: String {
        switch section {
        case .data: return "waveform.badge.magnifyingglass"
        case .amateur: return "dot.radiowaves.left.and.right"
        case .other: return "antenna.radiowaves.left.and.right"
        }
    }

    private var modeSidebar: some View {
        VStack(spacing: 0) {
            SidebarHeaderBar {
                Label(sectionHeaderTitle, systemImage: sectionHeaderIcon)
                    .font(.headline)
                Spacer()
            }

            Divider()

            List(sidebarModes, selection: Binding(
                get: { dataEngine.selectedMode },
                set: { newMode in
                    if dataEngine.selectedMode != newMode {
                        let wasRunning = dataEngine.isRunning
                        if wasRunning {
                            audioEngine.stop()
                            dataEngine.stop()
                        }
                        dataEngine.selectedMode = newMode
                        if wasRunning {
                            dataEngine.start(mode: newMode)
                        }
                    }
                }
            )) { mode in
                HStack(spacing: 10) {
                    Image(systemName: mode.iconName)
                        .frame(width: 20)
                        .foregroundStyle(mode.requiresHF ? .orange : .accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mode.displayName)
                            .font(.callout.weight(.medium))
                        Text(mode.frequencySummary)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    let badge = liveCountBadge(for: mode)
                    if !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.monospacedDigit().bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                    }
                }
                .padding(.vertical, 3)
                .tag(mode)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()

            VStack(spacing: 8) {
                Button {
                    let dir = engine.settings.recordingDirectoryURL
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                } label: {
                    Label("保存フォルダを開く", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            }
            .padding(10)
        }
    }

    private func liveCountBadge(for mode: DataMode) -> String {
        switch mode {
        case .adsb: return dataEngine.adsbAircraft.isEmpty ? "" : "\(dataEngine.adsbAircraft.count)"
        case .ais: return dataEngine.aisVessels.isEmpty ? "" : "\(dataEngine.aisVessels.count)"
        case .acars: return dataEngine.acarsStacks.isEmpty ? "" : "\(dataEngine.acarsStacks.count)"
        case .vdl2: return dataEngine.vdl2Messages.isEmpty ? "" : "\(dataEngine.vdl2Messages.count)"
        case .aprs: return dataEngine.aprsStations.isEmpty ? "" : "\(dataEngine.aprsStations.count)"
        case .dprs: return dataEngine.dprsStations.isEmpty ? "" : "\(dataEngine.dprsStations.count)"
        case .sonde: return dataEngine.sondeReadings.isEmpty ? "" : "\(dataEngine.sondeReadings.count)"
        case .meteor: return dataEngine.meteorTelemetry.linesDecoded == 0 ? "" : "\(dataEngine.meteorTelemetry.linesDecoded)L"
        case .wefax: return dataEngine.wefaxStatus.linesReceived == 0 ? "" : "\(dataEngine.wefaxStatus.linesReceived)L"
        case .navtex: return dataEngine.navtexMessages.isEmpty ? "" : "\(dataEngine.navtexMessages.count)"
        case .ft8: return dataEngine.ft8Messages.isEmpty ? "" : "\(dataEngine.ft8Messages.count)"
        case .cw: return dataEngine.cwStatus.charsDecoded == 0 ? "" : "\(dataEngine.cwStatus.charsDecoded)"
        case .sstv: return dataEngine.sstvStatus.imagesDecoded == 0 ? "" : "\(dataEngine.sstvStatus.imagesDecoded)"
        case .wspr: return dataEngine.wsprSpots.isEmpty ? "" : "\(dataEngine.wsprSpots.count)"
        case .rtty: return dataEngine.rttyStatus.charsDecoded == 0 ? "" : "\(dataEngine.rttyStatus.charsDecoded)"
        case .ism: return dataEngine.ismReadings.isEmpty ? "" : "\(dataEngine.ismReadings.count)"
        case .scanner: return dataEngine.panoPeaks.isEmpty ? "" : "\(dataEngine.panoPeaks.count)"
        case .dcr: return dataEngine.dcrEvents.isEmpty ? "" : "\(dataEngine.dcrEvents.count)"
        case .airband, .tokusho, .marine, .lcr, .policeDigital, .fireDigital, .railDigital, .railAnalog: return ""
        }
    }

    private var topBarTitle: String {
        switch dataEngine.selectedMode {
        case .cw: return "アマチュア帯 (\(dataEngine.cwRxMode.displayName))"
        case .airband: return "エアバンド (\(dataEngine.airbandMod.displayName))"
        case .tokusho: return "特定小電力 (NFM)"
        case .marine: return "マリン VHF (NFM)"
        case .lcr: return "LCR デジタル小電力 (RF モニタ)"
        case .dcr: return "DCR デジタル簡易無線 (ARIB STD-T98)"
        case .policeDigital: return "警察デジタル (RF モニタ)"
        case .fireDigital: return "消防デジタル (RF モニタ)"
        case .railDigital: return "鉄道デジタル (RF モニタ)"
        case .railAnalog: return "鉄道アナログ (NFM)"
        case .sstv: return "SSTV (\(dataEngine.sstvRxMod.rawValue))"
        case .rtty: return dataEngine.rttySubMode.displayName
        case .scanner: return "広帯域パノラマスキャナ"
        default: return dataEngine.selectedMode.displayName
        }
    }

    private var topControlBar: some View {
        let hasAudio = dataEngine.supportsAudioFeatures(for: dataEngine.selectedMode)
        return UnifiedTopControlBar(
            title: topBarTitle,
            subtitle: dataEngine.statusMessage,
            isReceiving: dataEngine.isRunning,
            onToggleReceive: {
                if dataEngine.isRunning {
                    audioEngine.stop()
                    dataEngine.stop()
                } else {
                    if dataEngine.selectedMode.isOther && !dataEngine.selectedMode.isDigitalMonitorOnly && !ui.isMuted && !dataEngine.monitorAudioEnabled {
                        dataEngine.setMonitorAudio(true)
                    }
                    if dataEngine.monitorAudioEnabled && !ui.isMuted { audioEngine.reset() }
                    dataEngine.start(mode: dataEngine.selectedMode)
                }
            },
            recordTitle: dataEngine.isAudioRecording
                ? String(format: "停止 (%.1f MB)", Double(dataEngine.audioRecordingBytes) / 1_048_576.0)
                : "録音 (\(engine.settings.radioRecordingFormat.rawValue.uppercased()))",
            isRecording: dataEngine.isAudioRecording,
            recordDisabled: !dataEngine.isRunning || !hasAudio,
            recordHelp: hasAudio ? "音声録音の開始/停止 (⌘R)" : "このモードは音声録音非対応",
            onToggleRecord: {
                dataEngine.toggleAudioRecording(format: engine.settings.radioRecordingFormat)
            },
            revealPath: dataEngine.lastAudioRecordedURL?.path ?? dataEngine.lastSavedPath,
            activeDeviceIndex: dataEngine.activeDeviceIndex,
            activeDeviceIsBlogV4: dataEngine.activeDeviceIsBlogV4,
            activeDeviceTooltip: dataEngine.activeDeviceIndex.map { "SDR #\($0): \(dataEngine.activeDeviceLabel)" } ?? "SDR 待機中",
            signalDbfs: dataEngine.signalDbfs,
            snrDb: dataEngine.snrDb,
            audioSupported: hasAudio,
            isAudioActive: dataEngine.monitorAudioEnabled && !ui.isMuted,
            volume: $ui.volume,
            muteHelp: hasAudio ? "復調音声のオン/オフ（ミュート切替 ⌘M）" : "このモードは音声出力非対応",
            onToggleMute: {
                if dataEngine.monitorAudioEnabled && !ui.isMuted {
                    audioEngine.stop()
                    dataEngine.setMonitorAudio(false)
                    ui.isMuted = true
                } else {
                    ui.isMuted = false
                    if ui.volume <= 0 { ui.volume = 0.8 }
                    audioEngine.volume = Float(ui.volume)
                    audioEngine.isMuted = false
                    audioEngine.reset()
                    dataEngine.setMonitorAudio(true)
                }
            },
            rfControl: {
                let targetKey = !dataEngine.activeDeviceKey.isEmpty
                    ? dataEngine.activeDeviceKey
                    : (engine.devices.first?.selectionKey ?? "")
                let label = !dataEngine.activeDeviceLabel.isEmpty
                    ? dataEngine.activeDeviceLabel
                    : (engine.devices.first(where: { $0.selectionKey == targetKey })?.displayLabel ?? "未接続")
                return TopBarRfControl(
                    deviceKey: targetKey,
                    deviceLabel: label,
                    refFreqHz: dataEngine.currentRefFreqHz,
                    isRunning: dataEngine.isRunning,
                    effectiveGainTenthDb: dataEngine.activeEffectiveGainTenthDb,
                    profile: engine.settings.rfProfile(forKey: targetKey),
                    onUpdateProfile: { engine.updateRfProfile($0, forKey: targetKey) }
                )
            }()
        )
    }

    @ViewBuilder
    private var hardwareAdvisoryBanner: some View {
        let mode = dataEngine.selectedMode
        if dataEngine.currentModeRequiresHF {
            if dataEngine.activeDeviceIsBlogV4 {
                advisory(
                    icon: "checkmark.circle.fill",
                    color: .green,
                    text: "RTL-SDR Blog V4 検出：内蔵 HF アップコンバータ経由で \(mode.shortName) 短波/中波帯を直接受信中。"
                )
            } else if engine.settings.radioUpconverterOffsetHz == 0 {
                advisory(
                    icon: "info.circle.fill",
                    color: .orange,
                    text: "中波/短波帯の受信には RTL-SDR Blog V4、外付けアップコンバータ、またはダイレクトサンプリング + 外部ループアンテナを推奨します。"
                )
            }
        } else if mode == .ft8 || mode == .cw || mode == .sstv || mode == .wspr || mode == .rtty {
            advisory(
                icon: "waveform",
                color: .blue,
                text: "VHF/UHF 帯で \(mode.shortName) を受信中。通常の RTL-SDR ドングルでそのまま受信可能です（短波帯を選ぶと Blog V4 / HF 設定に切り替わります）。"
            )
        } else if mode == .adsb {
            advisory(
                icon: "airplane.circle",
                color: .blue,
                text: "1090 MHz (2.0 MSPS) で ADS-B を受信中。FC0013 チューナーは上限 1100 MHz 付近のため、利得調整や屋外見通しのよい位置での受信が有効です。"
            )
        }
    }

    private func advisory(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(10)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var modeContent: some View {
        switch dataEngine.selectedMode {
        case .adsb: adsbView
        case .ais: aisView
        case .acars: acarsView
        case .vdl2: vdl2View
        case .aprs: aprsView
        case .dprs: dprsView
        case .sonde: sondeView
        case .meteor: meteorView
        case .wefax: wefaxView
        case .navtex: navtexView
        case .ft8: ft8View
        case .cw: cwView
        case .sstv: SstvModeView(dataEngine: dataEngine)
        case .wspr: WsprModeView(engine: engine, dataEngine: dataEngine)
        case .rtty: RttyPskModeView(dataEngine: dataEngine)
        case .ism: IsmModeView(dataEngine: dataEngine)
        case .airband, .tokusho, .marine, .lcr, .dcr, .policeDigital, .fireDigital, .railDigital, .railAnalog:
            OtherModesView(dataEngine: dataEngine, audioEngine: audioEngine)
        case .scanner:
            PanoramaScannerView(engine: engine, dataEngine: dataEngine, audioEngine: audioEngine)
        }
    }

    private func radarCenter(for targets: [RadarTarget]) -> (lat: Double, lon: Double) {
        if engine.settings.hasStationLocation || targets.isEmpty {
            return (engine.settings.stationLatitude, engine.settings.stationLongitude)
        }
        let avgLat = targets.map(\.lat).reduce(0, +) / Double(targets.count)
        let avgLon = targets.map(\.lon).reduce(0, +) / Double(targets.count)
        return (avgLat, avgLon)
    }

    private func qthLocationBar(range: Binding<RadarRangeOption>, effectiveRangeKm: Double) -> some View {
        QthRadarControlBar(
            engine: engine,
            dataEngine: dataEngine,
            qthGridText: $ui.qthGridText,
            range: range,
            effectiveRangeKm: effectiveRangeKm
        )
    }

    private func distanceLabel(lat: Double?, lon: Double?) -> String {
        guard engine.settings.hasStationLocation, let lat, let lon else { return "-" }
        let km = MaidenheadGrid.distanceKm(
            fromLat: engine.settings.stationLatitude,
            fromLon: engine.settings.stationLongitude,
            toLat: lat,
            toLon: lon
        )
        return String(format: "%.1f km", km)
    }

    private static let neonGreen = Color(red: 0.22, green: 1.0, blue: 0.28)
    private static let neonGreenText = Color(red: 0.16, green: 0.78, blue: 0.24)
    private static let igatePurple = Color(red: 0.78, green: 0.52, blue: 1.0)

    private var dataRfAnalyzerBox: some View {
        DataRfAnalyzerBox(dataEngine: dataEngine)
    }

    // MARK: - ADS-B View

    private var adsbView: some View {
        let targets: [RadarTarget] = dataEngine.adsbAircraft.compactMap { ac in
            guard let lat = ac.latitude, let lon = ac.longitude else { return nil }
            let ident = AviationLookup.resolveAdsb(icaoHex: ac.icaoHex, callsign: ac.callsign)
            let callsign = ac.callsign.trimmingCharacters(in: .whitespaces)
            let baseLabel = callsign.isEmpty ? ac.icaoHex : callsign
            let flagged = ident.flag.isEmpty ? baseLabel : "\(ident.flag) \(baseLabel)"
            let sub = ac.altitudeFt.map { "\($0)ft" } ?? ""
            let fullLabel = [flagged, sub].filter { !$0.isEmpty }.joined(separator: " ")
            let hidden = [ident.flag, sub].filter { !$0.isEmpty }.joined(separator: " ")
            return RadarTarget(
                id: ac.icaoHex,
                lat: lat,
                lon: lon,
                label: fullLabel,
                hiddenLabel: hidden,
                color: Self.neonGreen,
                headingDeg: ac.headingDeg
            )
        }
        let center = radarCenter(for: targets)
        let effectiveKm = RadarRangeOption.resolveKm(
            option: ui.adsbRadarRange,
            defaultKm: 200,
            centerLat: center.lat,
            centerLon: center.lon,
            targets: targets
        )
        return VStack(alignment: .leading, spacing: 12) {
            qthLocationBar(range: $ui.adsbRadarRange, effectiveRangeKm: effectiveKm)
            HStack(spacing: 14) {
                RadarCanvas(
                    defaultLat: engine.settings.stationLatitude,
                    defaultLon: engine.settings.stationLongitude,
                    centerFixed: engine.settings.hasStationLocation,
                    centerLabel: engine.settings.stationGridLocator,
                    rangeKm: effectiveKm,
                    isAutoRange: ui.adsbRadarRange == .auto,
                    showMap: dataEngine.showRadarMap,
                    hideLabels: dataEngine.hideRadarLabels,
                    targets: targets
                )
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    statCard("検出機数", "\(dataEngine.adsbAircraft.count) 機")
                    statCard("有効フレーム", "\(dataEngine.adsbFramesValid)")
                    statCard("1bit 訂正", "\(dataEngine.adsbFramesFixed)")
                    Spacer()
                }
                .frame(width: 150)
            }

            dataRfAnalyzerBox

            HStack {
                Text("検出航空機 (\(dataEngine.adsbAircraft.count) 機)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.saveAdsbText() }
                    .controlSize(.small)
                    .disabled(dataEngine.adsbAircraft.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.adsbAircraft.isEmpty)
            }

            Table(dataEngine.adsbAircraft) {
                TableColumn("ICAO") { Text($0.icaoHex).font(.caption.monospaced()) }
                TableColumn("便名") { ac in
                    let ident = AviationLookup.resolveAdsb(icaoHex: ac.icaoHex, callsign: ac.callsign)
                    HStack(spacing: 4) {
                        if !ident.flag.isEmpty {
                            Text(ident.flag).font(.caption)
                        }
                        Text(ac.callsign.isEmpty ? "-" : ac.callsign).font(.caption.bold())
                    }
                    .help(ident.tooltipText)
                }
                TableColumn("国籍 / 航空会社") { ac in
                    let ident = AviationLookup.resolveAdsb(icaoHex: ac.icaoHex, callsign: ac.callsign)
                    Text(ident.displayDetail.isEmpty ? "-" : ident.displayDetail)
                        .font(.caption2)
                        .foregroundStyle(ident.airlineName != nil ? .primary : .secondary)
                        .lineLimit(1)
                        .help(ident.tooltipText)
                }
                TableColumn("高度") { Text($0.altitudeFt.map { "\($0) ft" } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("速度") { Text($0.speedKt.map { String(format: "%.0f kt", $0) } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("方位") { Text($0.headingDeg.map { String(format: "%.0f°", $0) } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("座標") { ac in
                    if let lat = ac.latitude, let lon = ac.longitude {
                        Text(String(format: "%.3f, %.3f", lat, lon)).font(.caption2.monospacedDigit())
                    } else {
                        Text("-").font(.caption2)
                    }
                }
                TableColumn("信号") { Text(String(format: "%.1f dB", $0.signalDbfs)).font(.caption2.monospacedDigit()) }
                TableColumn("回数") { Text("\($0.messageCount)").font(.caption2.monospacedDigit()) }
            }
            .frame(minHeight: 240)
        }
    }

    // MARK: - AIS View

    private var aisView: some View {
        let targets: [RadarTarget] = dataEngine.aisVessels.compactMap { v in
            guard let lat = v.latitude, let lon = v.longitude else { return nil }
            let label = v.name.isEmpty ? "\(v.mmsi)" : v.name
            return RadarTarget(id: "\(v.mmsi)", lat: lat, lon: lon, label: label, color: .green)
        }
        let center = radarCenter(for: targets)
        let effectiveKm = RadarRangeOption.resolveKm(
            option: ui.aisRadarRange,
            defaultKm: 60,
            centerLat: center.lat,
            centerLon: center.lon,
            targets: targets
        )
        return VStack(alignment: .leading, spacing: 12) {
            qthLocationBar(range: $ui.aisRadarRange, effectiveRangeKm: effectiveKm)
            HStack(spacing: 14) {
                RadarCanvas(
                    defaultLat: engine.settings.stationLatitude,
                    defaultLon: engine.settings.stationLongitude,
                    centerFixed: engine.settings.hasStationLocation,
                    centerLabel: engine.settings.stationGridLocator,
                    rangeKm: effectiveKm,
                    isAutoRange: ui.aisRadarRange == .auto,
                    showMap: dataEngine.showRadarMap,
                    hideLabels: dataEngine.hideRadarLabels,
                    targets: targets
                )
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    statCard("検出船舶", "\(dataEngine.aisVessels.count) 隻")
                    statCard("Ch A (161.975)", "\(dataEngine.aisFramesA)")
                    statCard("Ch B (162.025)", "\(dataEngine.aisFramesB)")
                    Spacer()
                }
                .frame(width: 155)
            }

            dataRfAnalyzerBox

            HStack {
                Text("検出船舶 (\(dataEngine.aisVessels.count) 隻)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.saveAisText() }
                    .controlSize(.small)
                    .disabled(dataEngine.aisVessels.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.aisVessels.isEmpty)
            }

            Table(dataEngine.aisVessels) {
                TableColumn("MMSI") { Text("\($0.mmsi)").font(.caption.monospacedDigit()) }
                TableColumn("船名") { Text($0.name.isEmpty ? "-" : $0.name).font(.caption.bold()) }
                TableColumn("種別") { Text($0.shipTypeLabel).font(.caption) }
                TableColumn("速度") { Text($0.speedKt.map { String(format: "%.1f kt", $0) } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("針路") { Text($0.courseDeg.map { String(format: "%.0f°", $0) } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("目的地") { Text($0.destination.isEmpty ? "-" : $0.destination).font(.caption) }
                TableColumn("Ch") { Text($0.channel).font(.caption.bold()) }
            }
            .frame(minHeight: 220)
        }
    }

    // MARK: - ACARS View

    private var acarsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker("地域", selection: Binding(
                    get: { dataEngine.acarsRegion },
                    set: { dataEngine.updateAcarsRegion($0) }
                )) {
                    ForEach(AcarsRegion.allCases) { r in
                        Text(r.displayName).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 210)

                ForEach(Array(dataEngine.acarsRegion.freqsHz.enumerated()), id: \.offset) { idx, hz in
                    let cnt = idx < dataEngine.acarsChanCounts.count ? dataEngine.acarsChanCounts[idx] : 0
                    Text(String(format: "%.3f MHz (%llu)", Double(hz) / 1_000_000.0, cnt))
                        .font(.caption2.monospacedDigit().bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            cnt > 0 ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.14),
                            in: Capsule()
                        )
                }
                Spacer()
            }

            HStack(spacing: 10) {
                statPill("便 / 機数", "\(dataEngine.acarsStacks.count)")
                statPill("受信", "\(dataEngine.acarsCount) 件")
                statPill("CRC ERR", "\(dataEngine.acarsCrcFailures)")
                Spacer()
                Button("TXT保存") { dataEngine.saveAcarsText() }
                    .controlSize(.small)
                    .disabled(dataEngine.acarsMessages.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.acarsStacks.isEmpty && dataEngine.acarsMessages.isEmpty && dataEngine.acarsCount == 0 && dataEngine.acarsCrcFailures == 0)
            }

            dataRfAnalyzerBox

            if dataEngine.acarsStacks.isEmpty {
                let freqText = dataEngine.acarsRegion.freqsHz
                    .map { String(format: "%.3f", Double($0) / 1_000_000.0) }
                    .joined(separator: " / ")
                ContentUnavailableView(
                    "ACARS メッセージ待機中",
                    systemImage: "envelope.badge",
                    description: Text("\(freqText) MHz を4波同時監視しています。")
                )
                .frame(minHeight: 240)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(dataEngine.acarsStacks) { stack in
                        let ident = AviationLookup.resolveAcars(
                            registration: stack.registration,
                            flightNumber: stack.flightNumber,
                            label: stack.lastLabel
                        )
                        let sortedLabels = stack.labelCounts.sorted { lhs, rhs in
                            if lhs.key == stack.lastLabel { return true }
                            if rhs.key == stack.lastLabel { return false }
                            if lhs.value != rhs.value { return lhs.value > rhs.value }
                            return lhs.key < rhs.key
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(timeString(stack.lastSeen))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(stack.lastFreqMHzString)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(String(format: "%.1f dB", stack.lastSignalDbfs))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 3) {
                                    if !ident.flag.isEmpty {
                                        Text(ident.flag)
                                            .font(.caption)
                                            .help(ident.countryName)
                                    }
                                    Text(stack.registration)
                                        .font(.caption.bold())
                                }
                                if !stack.flightNumber.isEmpty {
                                    HStack(spacing: 4) {
                                        Text(stack.flightNumber)
                                            .font(.caption.bold())
                                            .foregroundStyle(.blue)
                                        if let airline = ident.airlineName {
                                            Text("(\(airline))")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                } else if !ident.isGroundStation && !ident.displayDetail.isEmpty {
                                    Text(ident.displayDetail)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(sortedLabels, id: \.key) { lbl, cnt in
                                    Text(cnt > 1 ? "\(lbl) ×\(cnt)" : lbl)
                                        .font(.caption2.monospacedDigit())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(
                                            (lbl == stack.lastLabel ? Color.accentColor : Color.secondary).opacity(0.16),
                                            in: Capsule()
                                        )
                                }
                                Spacer()
                                Text("×\(stack.totalCount)")
                                    .font(.caption2.monospacedDigit().bold())
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.2), in: Capsule())
                            }

                            if !stack.textEntries.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(stack.textEntries.enumerated()), id: \.element.id) { idx, entry in
                                        if idx > 0 {
                                            Divider()
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(timeString(entry.timestamp))
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                Text(entry.freqMHzString)
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                Text("\(entry.label) · \(entry.labelDescription)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                if entry.repeatCount > 1 {
                                                    Text("×\(entry.repeatCount)")
                                                        .font(.caption2.monospacedDigit().bold())
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 0.5)
                                                        .background(Color.orange.opacity(0.18), in: Capsule())
                                                }
                                                Spacer()
                                            }
                                            Text(entry.text)
                                                .font(.caption.monospaced())
                                                .textSelection(.enabled)
                                        }
                                    }
                                }
                                .padding(8)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    // MARK: - VDL Mode 2 View

    private var filteredVdl2Messages: [Vdl2Message] {
        switch dataEngine.vdl2FilterMode {
        case .acarsOnly:
            return dataEngine.vdl2Messages.filter(\.isAcars)
        case .acarsAndXid:
            return dataEngine.vdl2Messages.filter { $0.isAcars || $0.isXid }
        case .all:
            return dataEngine.vdl2Messages
        }
    }

    private var vdl2View: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker("地域", selection: Binding(
                    get: { dataEngine.vdl2Region },
                    set: { dataEngine.updateVdl2Region($0) }
                )) {
                    ForEach(Vdl2Region.allCases) { r in
                        Text(r.displayName).tag(r)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 220)

                ForEach(Array(dataEngine.vdl2Region.freqsHz.enumerated()), id: \.offset) { idx, hz in
                    let cnt = idx < dataEngine.vdl2ChanCounts.count ? dataEngine.vdl2ChanCounts[idx] : 0
                    Text(String(format: "%.3f (%llu)", Double(hz) / 1_000_000.0, cnt))
                        .font(.caption2.monospacedDigit().bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            cnt > 0 ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.14),
                            in: Capsule()
                        )
                }
                Spacer()
            }

            HStack(spacing: 10) {
                statPill("受信", "\(dataEngine.vdl2FramesOk)")
                statPill("ACARS", "\(dataEngine.vdl2AcarsCount)")
                statPill("RS訂正", "\(dataEngine.vdl2RsCorrected)")
                statPill("CRC ERR", "\(dataEngine.vdl2CrcFailures)")
                Spacer()
                Picker("表示", selection: $dataEngine.vdl2FilterMode) {
                    ForEach(Vdl2FilterMode.allCases) { f in
                        Text(f.displayName).tag(f)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 125)
                Button("TXT保存") { dataEngine.saveVdl2Text() }
                    .controlSize(.small)
                    .disabled(dataEngine.vdl2Messages.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.vdl2Messages.isEmpty && dataEngine.vdl2FramesOk == 0 && dataEngine.vdl2CrcFailures == 0)
            }

            dataRfAnalyzerBox

            let items = filteredVdl2Messages
            if items.isEmpty {
                ContentUnavailableView(
                    "VDL Mode 2 メッセージ待機中",
                    systemImage: "antenna.radiowaves.left.and.right.circle",
                    description: Text(
                        dataEngine.vdl2FramesOk > 0
                            ? "フレーム受信済み (\(dataEngine.vdl2FramesOk) 件)。表示フィルタを「全フレーム」にすると制御フレームも表示できます。"
                            : "136.975 MHz などの D8PSK 31.5 kbps バーストを同時監視しています。"
                    )
                )
                .frame(minHeight: 240)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(items) { m in
                        let adsbIdent = AviationLookup.resolveAdsb(
                            icaoHex: m.icaoHex,
                            callsign: m.acars?.flightNumber ?? ""
                        )
                        let acarsIdent = m.acars.map {
                            AviationLookup.resolveAcars(
                                registration: $0.registration,
                                flightNumber: $0.flightNumber,
                                label: $0.label
                            )
                        }
                        let flag = (acarsIdent?.flag.isEmpty == false ? acarsIdent!.flag : adsbIdent.flag)
                        let country = (acarsIdent?.flag.isEmpty == false ? acarsIdent!.countryName : adsbIdent.countryName)
                        let airline = acarsIdent?.airlineName ?? adsbIdent.airlineName

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(timeString(m.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(m.freqMHzString)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(m.fromAircraft ? "AIR→GND" : "GND→AIR")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        (m.fromAircraft ? Color.blue : Color.orange).opacity(0.16),
                                        in: Capsule()
                                    )
                                HStack(spacing: 3) {
                                    if !flag.isEmpty {
                                        Text(flag)
                                            .font(.caption)
                                            .help(country)
                                    }
                                    Text(m.icaoHex)
                                        .font(.caption.monospaced().bold())
                                }
                                if let a = m.acars {
                                    Text(a.registration)
                                        .font(.caption.bold())
                                    if !a.flightNumber.isEmpty {
                                        Text(a.flightNumber)
                                            .font(.caption.bold())
                                            .foregroundStyle(.blue)
                                    }
                                    if let airline {
                                        Text("(\(airline))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("\(a.label) · \(a.labelDescription)")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.green.opacity(0.16), in: Capsule())
                                } else {
                                    Text(m.frameType)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.16), in: Capsule())
                                    Text(m.summary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if m.isOnGround {
                                    Text("GND")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                                Text(String(format: "%+.1f ppm", m.ppm))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if let a = m.acars, !a.text.isEmpty {
                                Text(a.text)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            } else if !m.rawHexPreview.isEmpty && dataEngine.vdl2FilterMode == .all {
                                Text(m.rawHexPreview)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var aprsSelectedPresetId: String {
        DataFreqPreset.aprsPresets.first(where: {
            $0.freqHz == dataEngine.aprsFreqHz && $0.aprsModeRaw == dataEngine.aprsMode.rawValue
        })?.id ?? "custom"
    }

    private func applyDprsFreqInput() {
        let trimmed = ui.dprsFreqText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mhz = Double(trimmed), mhz >= 24.0, mhz <= 1700.0 else { return }
        let hz = UInt32((mhz * 1_000_000.0).rounded())
        ui.dprsFreqText = String(format: "%.3f", Double(hz) / 1_000_000.0)
        dataEngine.updateDprsFreq(hz)
    }

    private var ft8SelectedPresetId: String {
        DataFreqPreset.ft8Presets.first(where: { $0.freqHz == dataEngine.ft8FreqHz })?.id ?? "custom"
    }

    // MARK: - APRS View

    private var aprsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("周波数", selection: Binding(
                    get: { aprsSelectedPresetId },
                    set: { id in
                        guard let p = DataFreqPreset.aprsPresets.first(where: { $0.id == id }) else { return }
                        let mode = p.aprsModeRaw.flatMap(AprsChannelMode.init(rawValue:)) ?? .afsk1200Only
                        ui.aprsFreqText = String(format: "%.3f", Double(p.freqHz) / 1_000_000.0)
                        dataEngine.updateAprsPreset(freqHz: p.freqHz, mode: mode)
                    }
                )) {
                    ForEach(DataFreqPreset.aprsPresets) { p in
                        Text(p.label).tag(p.id)
                    }
                    if aprsSelectedPresetId == "custom" {
                        Text(String(format: "手動設定 (%.3f MHz)", Double(dataEngine.aprsFreqHz) / 1_000_000.0)).tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 390)

                TextField("MHz", text: $ui.aprsFreqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 82)
                    .onSubmit {
                        if let mhz = Double(ui.aprsFreqText), mhz >= 24 && mhz <= 1700 {
                            dataEngine.updateAprsPreset(freqHz: UInt32((mhz * 1_000_000.0).rounded()), mode: .afsk1200Only)
                        }
                    }
                Spacer()
            }

            let directColor = Color(red: 0.22, green: 1.0, blue: 0.28)
            let igateColor = Color(red: 0.78, green: 0.52, blue: 1.0)
            let aprsTargets: [RadarTarget] = dataEngine.aprsStations.compactMap { st in
                guard let lat = st.latitude, let lon = st.longitude else { return nil }
                if st.viaIgate != nil {
                    return RadarTarget(id: st.callsign, lat: lat, lon: lon, label: "\(st.callsign) [IG]", color: igateColor, isRelayed: true)
                }
                return RadarTarget(id: st.callsign, lat: lat, lon: lon, label: st.callsign, color: directColor)
            }
            let aprsCenter = radarCenter(for: aprsTargets)
            let aprsEffectiveKm = RadarRangeOption.resolveKm(
                option: ui.aprsRadarRange,
                defaultKm: 120,
                centerLat: aprsCenter.lat,
                centerLon: aprsCenter.lon,
                targets: aprsTargets
            )
            let igateCount = dataEngine.aprsStations.filter { $0.viaIgate != nil }.count

            qthLocationBar(range: $ui.aprsRadarRange, effectiveRangeKm: aprsEffectiveKm)
            HStack(spacing: 14) {
                RadarCanvas(
                    defaultLat: engine.settings.stationLatitude,
                    defaultLon: engine.settings.stationLongitude,
                    centerFixed: engine.settings.hasStationLocation,
                    centerLabel: engine.settings.stationGridLocator,
                    rangeKm: aprsEffectiveKm,
                    isAutoRange: ui.aprsRadarRange == .auto,
                    showMap: dataEngine.showRadarMap,
                    hideLabels: dataEngine.hideRadarLabels,
                    legendItems: [
                        RadarLegendItem(id: "direct", label: "直接", color: directColor, isDiamond: false),
                        RadarLegendItem(id: "igate", label: "IGate経由", color: igateColor, isDiamond: true),
                    ],
                    targets: aprsTargets
                )
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    statCard("検出局数", "\(dataEngine.aprsStations.count) 局")
                    statCard("1200 bps", "\(dataEngine.aprsFrames1200)")
                    statCard("9600 bps", "\(dataEngine.aprsFrames9600)")
                    if igateCount > 0 {
                        statPill("IGate経由", "\(igateCount) 局")
                    }
                    Spacer()
                }
                .frame(width: 150)
            }

            dataRfAnalyzerBox

            HStack {
                Text("検出局 (\(dataEngine.aprsStations.count) 局)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.saveAprsStationsText() }
                    .controlSize(.small)
                    .disabled(dataEngine.aprsStations.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.aprsStations.isEmpty && dataEngine.aprsPackets.isEmpty)
            }

            Table(dataEngine.aprsStations) {
                TableColumn("コールサイン") { Text($0.callsign).font(.caption.monospaced().bold()) }
                TableColumn("種別") { Text($0.packetType).font(.caption) }
                TableColumn("経路") { st in
                    if let igate = st.viaIgate {
                        Text("IGate: \(igate)")
                            .font(.caption2.monospaced().bold())
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.16), in: Capsule())
                    } else {
                        Text("直接")
                            .font(.caption2.bold())
                            .foregroundStyle(Color(red: 0.16, green: 0.78, blue: 0.24))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(red: 0.22, green: 1.0, blue: 0.28).opacity(0.18), in: Capsule())
                    }
                }
                TableColumn("座標") { st in
                    if let lat = st.latitude, let lon = st.longitude {
                        Text(String(format: "%.4f, %.4f", lat, lon)).font(.caption2.monospacedDigit())
                    } else {
                        Text("-").font(.caption2)
                    }
                }
                TableColumn("高度") { Text($0.altitudeM.map { String(format: "%.0f m", $0) } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("距離") { Text(distanceLabel(lat: $0.latitude, lon: $0.longitude)).font(.caption2.monospacedDigit()) }
                TableColumn("速度") { Text($0.speedKt.map { String(format: "%.0f kt", $0) } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("baud") { Text("\($0.lastBaud)").font(.caption2.monospacedDigit()) }
                TableColumn("コメント") { Text($0.comment).font(.caption2).lineLimit(1) }
            }
            .frame(minHeight: 180)

            if !dataEngine.aprsPackets.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("受信パケットログ (\(dataEngine.aprsPackets.count) 件)")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("TXT保存") { dataEngine.saveAprsText() }
                                .controlSize(.small)
                                .disabled(dataEngine.aprsPackets.isEmpty)
                            Button("CLEAR") { dataEngine.clearAprsLog() }
                                .controlSize(.small)
                        }
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(dataEngine.aprsPackets.prefix(40)) { pkt in
                                HStack(spacing: 8) {
                                    Text(timeString(pkt.timestamp))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text("\(pkt.baudRate)")
                                        .font(.caption2.monospacedDigit().bold())
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(pkt.baudRate == 9600 ? Color.purple.opacity(0.2) : Color.blue.opacity(0.2), in: Capsule())
                                    if let igate = pkt.viaIgate {
                                        Text("IGate \(igate)")
                                            .font(.caption2.monospaced().bold())
                                            .foregroundStyle(.purple)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.purple.opacity(0.16), in: Capsule())
                                    } else {
                                        Text("直接")
                                            .font(.caption2.bold())
                                            .foregroundStyle(Color(red: 0.16, green: 0.78, blue: 0.24))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color(red: 0.22, green: 1.0, blue: 0.28).opacity(0.18), in: Capsule())
                                    }
                                    Text(pkt.tnc2String)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                        .lineLimit(2)
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - D-PRS (D-STAR) View

    private var dprsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("周波数")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("438.010", text: $ui.dprsFreqText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
                    .frame(width: 96)
                    .onSubmit { applyDprsFreqInput() }
                Text("MHz")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("確定") {
                    applyDprsFreqInput()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Divider()
                    .frame(height: 18)

                Button("438.010 MHz (シンプレックス)") {
                    ui.dprsFreqText = "438.010"
                    dataEngine.updateDprsFreq(438_010_000)
                }
                .controlSize(.small)
                .disabled(dataEngine.dprsFreqHz == 438_010_000)

                Spacer()

                Text(String(format: "設定中: %.3f MHz", Double(dataEngine.dprsFreqHz) / 1_000_000.0))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                lockBadge("DV SYNC", active: dataEngine.dprsSynced)
                statPill("ヘッダ OK", "\(dataEngine.dprsHeadersOk)")
                statPill("CRC ERR", "\(dataEngine.dprsHeadersErr)")
                statPill("Slow Data", "\(dataEngine.dprsSlowOk)")
                Spacer()
            }

            if let hdr = dataEngine.dprsActiveHeader {
                HStack(spacing: 16) {
                    statPill("MY", hdr.fullMyCall)
                    statPill("YOUR", hdr.yourCall)
                    statPill("RPT1", hdr.rpt1)
                    statPill("RPT2", hdr.rpt2)
                    Spacer()
                }
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }

            let dprsTargets: [RadarTarget] = dataEngine.dprsStations.compactMap { st in
                guard let lat = st.latitude, let lon = st.longitude else { return nil }
                if st.viaIgate != nil {
                    return RadarTarget(id: st.callsign, lat: lat, lon: lon, label: "\(st.callsign) [IG]", color: Self.igatePurple, isRelayed: true)
                }
                return RadarTarget(id: st.callsign, lat: lat, lon: lon, label: st.callsign, color: Self.neonGreen)
            }
            let dprsCenter = radarCenter(for: dprsTargets)
            let dprsEffectiveKm = RadarRangeOption.resolveKm(
                option: ui.dprsRadarRange,
                defaultKm: 120,
                centerLat: dprsCenter.lat,
                centerLon: dprsCenter.lon,
                targets: dprsTargets
            )

            qthLocationBar(range: $ui.dprsRadarRange, effectiveRangeKm: dprsEffectiveKm)
            HStack(spacing: 14) {
                RadarCanvas(
                    defaultLat: engine.settings.stationLatitude,
                    defaultLon: engine.settings.stationLongitude,
                    centerFixed: engine.settings.hasStationLocation,
                    centerLabel: engine.settings.stationGridLocator,
                    rangeKm: dprsEffectiveKm,
                    isAutoRange: ui.dprsRadarRange == .auto,
                    showMap: dataEngine.showRadarMap,
                    hideLabels: dataEngine.hideRadarLabels,
                    legendItems: [
                        RadarLegendItem(id: "direct", label: "直接", color: Self.neonGreen, isDiamond: false),
                        RadarLegendItem(id: "igate", label: "IGate経由", color: Self.igatePurple, isDiamond: true),
                    ],
                    targets: dprsTargets
                )
                .frame(height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    statCard("検出局数", "\(dataEngine.dprsStations.count) 局")
                    statCard("イベント数", "\(dataEngine.dprsEvents.count) 件")
                    Spacer()
                }
                .frame(width: 145)
            }

            dataRfAnalyzerBox

            HStack {
                Text("検出局 (\(dataEngine.dprsStations.count) 局)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.saveDprsStationsText() }
                    .controlSize(.small)
                    .disabled(dataEngine.dprsStations.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.dprsStations.isEmpty && dataEngine.dprsEvents.isEmpty)
            }

            Table(dataEngine.dprsStations) {
                TableColumn("コールサイン") { Text($0.callsign).font(.caption.monospaced().bold()) }
                TableColumn("種別") { Text($0.sourceKind).font(.caption) }
                TableColumn("経路") { st in
                    if let igate = st.viaIgate {
                        Text("IGate: \(igate)")
                            .font(.caption2.monospaced().bold())
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.16), in: Capsule())
                    } else {
                        Text("直接")
                            .font(.caption2.bold())
                            .foregroundStyle(Self.neonGreenText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Self.neonGreen.opacity(0.18), in: Capsule())
                    }
                }
                TableColumn("座標") { st in
                    if let lat = st.latitude, let lon = st.longitude {
                        Text(String(format: "%.4f, %.4f", lat, lon)).font(.caption2.monospacedDigit())
                    } else {
                        Text("-").font(.caption2)
                    }
                }
                TableColumn("高度") { Text($0.altitudeM.map { String(format: "%.0f m", $0) } ?? "-").font(.caption.monospacedDigit()) }
                TableColumn("距離") { Text(distanceLabel(lat: $0.latitude, lon: $0.longitude)).font(.caption2.monospacedDigit()) }
                TableColumn("メッセージ") { Text($0.message).font(.caption2).lineLimit(1) }
            }
            .frame(minHeight: 170)

            if !dataEngine.dprsEvents.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("D-STAR / D-PRS イベントログ (\(dataEngine.dprsEvents.count) 件)")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("TXT保存") { dataEngine.saveDprsText() }
                                .controlSize(.small)
                                .disabled(dataEngine.dprsEvents.isEmpty)
                            Button("CLEAR") { dataEngine.clearDprsLog() }
                                .controlSize(.small)
                        }
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(dataEngine.dprsEvents.prefix(40)) { ev in
                                HStack(spacing: 8) {
                                    Text(timeString(ev.timestamp))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text(ev.kind)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.2), in: Capsule())
                                    Text(ev.callsign)
                                        .font(.caption.monospaced().bold())
                                    Text(ev.text)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - FT8 View

    private var ft8View: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("バンド", selection: Binding(
                    get: { ft8SelectedPresetId },
                    set: { id in
                        guard let p = DataFreqPreset.ft8Presets.first(where: { $0.id == id }) else { return }
                        ui.ft8FreqText = String(format: "%.3f", Double(p.freqHz) / 1_000_000.0)
                        dataEngine.updateFt8Freq(p.freqHz)
                    }
                )) {
                    ForEach(DataFreqPreset.ft8Presets) { p in
                        Text(p.label).tag(p.id)
                    }
                    if ft8SelectedPresetId == "custom" {
                        Text(String(format: "手動設定 (%.3f MHz)", Double(dataEngine.ft8FreqHz) / 1_000_000.0)).tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 360)

                TextField("MHz", text: $ui.ft8FreqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 82)
                    .onSubmit {
                        if let mhz = Double(ui.ft8FreqText), mhz >= 0.5 && mhz <= 1700 {
                            dataEngine.updateFt8Freq(UInt32((mhz * 1_000_000.0).rounded()))
                        }
                    }
                HStack(spacing: 4) {
                    Button("-1k") {
                        dataEngine.nudgeFt8Freq(deltaHz: -1_000)
                        ui.ft8FreqText = String(format: "%.3f", Double(dataEngine.ft8FreqHz) / 1_000_000.0)
                    }
                    Button("-100") {
                        dataEngine.nudgeFt8Freq(deltaHz: -100)
                        ui.ft8FreqText = String(format: "%.3f", Double(dataEngine.ft8FreqHz) / 1_000_000.0)
                    }
                    Button("+100") {
                        dataEngine.nudgeFt8Freq(deltaHz: 100)
                        ui.ft8FreqText = String(format: "%.3f", Double(dataEngine.ft8FreqHz) / 1_000_000.0)
                    }
                    Button("+1k") {
                        dataEngine.nudgeFt8Freq(deltaHz: 1_000)
                        ui.ft8FreqText = String(format: "%.3f", Double(dataEngine.ft8FreqHz) / 1_000_000.0)
                    }
                }
                .controlSize(.small)
                Spacer()
            }

            HStack(spacing: 12) {
                ProgressView(value: Double(dataEngine.ft8Status.slotProgress))
                    .frame(width: 180)
                Text("UTC残 \(dataEngine.ft8Status.slotSecondsRemaining)s")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                lockBadge("復号中", active: dataEngine.ft8Status.isDecoding)
                statPill("直前スロット", "\(dataEngine.ft8Status.lastSlotDecoded) 件")
                statPill("累計", "\(dataEngine.ft8Status.totalDecoded) 件")
                Spacer()
            }

            let ft8Targets: [RadarTarget] = {
                var seen = Set<String>()
                var out: [RadarTarget] = []
                for msg in dataEngine.ft8Messages {
                    guard let cg = msg.senderCallsignAndGrid,
                          !seen.contains(cg.callsign),
                          let coord = MaidenheadGrid.toCoordinate(cg.grid) else { continue }
                    seen.insert(cg.callsign)
                    let col: Color = msg.snrDb >= -5 ? Self.neonGreen : (msg.snrDb >= -15 ? .yellow : .orange)
                    out.append(RadarTarget(
                        id: cg.callsign,
                        lat: coord.lat,
                        lon: coord.lon,
                        label: "\(cg.callsign) (\(cg.grid))",
                        color: col
                    ))
                }
                return out
            }()
            let ft8Center = radarCenter(for: ft8Targets)
            let ft8EffectiveKm = RadarRangeOption.resolveKm(
                option: ui.ft8RadarRange,
                defaultKm: 400,
                centerLat: ft8Center.lat,
                centerLon: ft8Center.lon,
                targets: ft8Targets
            )
            let ft8MaxKm: Double? = (engine.settings.hasStationLocation && !ft8Targets.isEmpty)
                ? ft8Targets.map {
                    MaidenheadGrid.distanceKm(
                        fromLat: engine.settings.stationLatitude,
                        fromLon: engine.settings.stationLongitude,
                        toLat: $0.lat,
                        toLon: $0.lon
                    )
                }.max()
                : nil

            qthLocationBar(range: $ui.ft8RadarRange, effectiveRangeKm: ft8EffectiveKm)
            HStack(spacing: 14) {
                RadarCanvas(
                    defaultLat: engine.settings.stationLatitude,
                    defaultLon: engine.settings.stationLongitude,
                    centerFixed: engine.settings.hasStationLocation,
                    centerLabel: engine.settings.stationGridLocator,
                    rangeKm: ft8EffectiveKm,
                    isAutoRange: ui.ft8RadarRange == .auto,
                    showMap: dataEngine.showRadarMap,
                    hideLabels: dataEngine.hideRadarLabels,
                    drawPathsFromCenter: engine.settings.hasStationLocation,
                    legendItems: [
                        RadarLegendItem(id: "hi", label: "≥-5dB", color: Self.neonGreen, isDiamond: false),
                        RadarLegendItem(id: "mid", label: "-15..-5", color: .yellow, isDiamond: false),
                        RadarLegendItem(id: "lo", label: "<-15dB", color: .orange, isDiamond: false),
                    ],
                    targets: ft8Targets
                )
                .frame(height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    statCard("地図局数", "\(ft8Targets.count) 局")
                    statCard("最遠距離", ft8MaxKm.map { String(format: "%.0f km", $0) } ?? "-")
                    statCard("累計復号", "\(dataEngine.ft8Status.totalDecoded) 件")
                    Spacer()
                }
                .frame(width: 145)
            }

            GroupBox {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Text("RF スペクトラム / ウォーターフォール（クリックで +1.5 kHz に同調）")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Picker("スパン", selection: Binding(
                            get: { dataEngine.ft8RfSpanHz },
                            set: { dataEngine.updateFt8RfSpan($0) }
                        )) {
                            Text("24 kHz").tag(Float(24_000))
                            Text("50 kHz").tag(Float(50_000))
                            Text("100 kHz").tag(Float(100_000))
                        }
                        .pickerStyle(.menu)
                        .frame(width: 96)
                        .controlSize(.small)
                        Picker("表示", selection: $dataEngine.rfDisplayMode) {
                            ForEach(RfDisplayMode.allCases) { m in
                                Text(m.displayName).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 220)
                        .controlSize(.small)
                        Button("CLEAR") { dataEngine.clearDataWaterfall() }
                            .controlSize(.small)
                            .disabled(dataEngine.dataWaterfallImage == nil && dataEngine.spectrum.allSatisfy { $0 <= -89.5 })
                    }

                    RfStackedAnalyzerView(
                        displayMode: dataEngine.rfDisplayMode,
                        bins: dataEngine.spectrum,
                        waterfallImage: dataEngine.dataWaterfallImage,
                        displayCenterHz: dataEngine.dataRfDisplayCenterHz,
                        tunedFreqHz: dataEngine.dataRfTunedFreqHz,
                        spanHz: dataEngine.dataRfSpanHz
                    ) { clickedHz in
                        let dialTarget = clickedHz > 1_500 ? (clickedHz - 1_500) : clickedHz
                        let delta = Int(Int64(dialTarget) - Int64(dataEngine.ft8FreqHz))
                        dataEngine.nudgeFt8Freq(deltaHz: delta)
                        ui.ft8FreqText = String(format: "%.3f", Double(dataEngine.ft8FreqHz) / 1_000_000.0)
                    }
                }
            }

            GroupBox {
                VStack(spacing: 4) {
                    HStack {
                        Text("音声ウォーターフォール (200–3000 Hz · 帯域全体を一括監視)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("PNG保存") { dataEngine.saveFt8WaterfallPNG() }
                            .controlSize(.small)
                            .disabled(dataEngine.ft8WaterfallImage == nil)
                        Button("CLEAR") { dataEngine.clearFt8Waterfall() }
                            .controlSize(.small)
                            .disabled(dataEngine.ft8WaterfallImage == nil)
                    }
                    if let img = dataEngine.ft8WaterfallImage {
                        Image(decorative: img, scale: 1.0)
                            .resizable()
                            .interpolation(.none)
                            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Rectangle()
                            .fill(Color(red: 0.04, green: 0.08, blue: 0.14))
                            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 150)
                            .overlay(Text("受信開始でウォーターフォールを表示します").font(.caption).foregroundStyle(.secondary))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    HStack {
                        Text("200 Hz")
                        Spacer()
                        Text("500 Hz")
                        Spacer()
                        Text("1000 Hz")
                        Spacer()
                        Text("1500 Hz")
                        Spacer()
                        Text("2000 Hz")
                        Spacer()
                        Text("2500 Hz")
                        Spacer()
                        Text("3000 Hz")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                }
            }

            HStack {
                Text("受信ログ (\(dataEngine.ft8Messages.count) 件)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("TXT保存") { dataEngine.saveFt8Text() }
                    .controlSize(.small)
                    .disabled(dataEngine.ft8Messages.isEmpty)
                Button("CLEAR") { dataEngine.clearFt8Log() }
                    .controlSize(.small)
                    .disabled(dataEngine.ft8Messages.isEmpty)
            }

            Table(dataEngine.ft8Messages) {
                TableColumn("UTC") { Text(utcTimeString($0.timestamp)).font(.caption.monospacedDigit()) }
                TableColumn("dB") { Text(String(format: "%+.0f", $0.snrDb)).font(.caption.monospacedDigit()) }
                TableColumn("DT") { Text(String(format: "%+.1f", $0.dtSec)).font(.caption.monospacedDigit()) }
                TableColumn("Freq") { Text(String(format: "%.0f Hz", $0.freqHz)).font(.caption.monospacedDigit()) }
                TableColumn("メッセージ") { msg in
                    Text(msg.text)
                        .font(.caption.monospaced().weight(msg.isCQ ? .bold : .regular))
                        .foregroundStyle(msg.isCQ ? .green : .primary)
                        .textSelection(.enabled)
                }
            }
            .frame(minHeight: 240)
        }
    }

    // MARK: - Morse (CW) & Amateur Band Receiver View

    private var cwSelectedBand: CwBandPreset? {
        dataEngine.cwBands.first(where: {
            dataEngine.cwFreqHz >= $0.minFreqHz && dataEngine.cwFreqHz <= $0.maxFreqHz && $0.rxMode == dataEngine.cwRxMode
        }) ?? dataEngine.cwBands.first(where: {
            dataEngine.cwFreqHz >= $0.minFreqHz && dataEngine.cwFreqHz <= $0.maxFreqHz
        })
    }

    private var cwSelectedBandId: String {
        cwSelectedBand?.id ?? "custom"
    }

    private func cwApplyFreq(_ hz: UInt32) {
        let clamped = max(100_000, min(1_700_000_000, hz))
        ui.cwFreqText = String(format: "%.4f", Double(clamped) / 1_000_000.0)
        dataEngine.retuneCwFrequency(clamped)
    }

    private var cwView: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Row 1: External JSON Band Dropdown + Edit/Reload/Save
            HStack(spacing: 8) {
                Picker("バンド", selection: Binding(
                    get: { cwSelectedBandId },
                    set: { id in
                        guard let band = dataEngine.cwBands.first(where: { $0.id == id }) else { return }
                        ui.cwFreqText = String(format: "%.4f", Double(band.freqHz) / 1_000_000.0)
                        dataEngine.selectCwBand(band)
                    }
                )) {
                    ForEach(dataEngine.cwBands.sorted { $0.freqHz < $1.freqHz }) { band in
                        Text(band.label).tag(band.id)
                    }
                    if cwSelectedBandId == "custom" {
                        Text(String(format: "手動設定 (%.4f MHz)", Double(dataEngine.cwFreqHz) / 1_000_000.0)).tag("custom")
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 320)

                Button {
                    let url = CwBandStore.fileURL
                    _ = CwBandStore.load()
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("設定編集", systemImage: "square.and.pencil")
                }
                .controlSize(.small)
                .help("cw_bands.json を開いてバンド一覧を編集")

                Button {
                    dataEngine.reloadCwBands()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("cw_bands.json を再読込")

                Button("初期値") {
                    dataEngine.resetCwBandsToDefault()
                }
                .controlSize(.small)
                .help("cw_bands.json をデフォルト構成にリセット")

                Spacer()
            }

            // Row 2: Amateur Receiver Tuning Card (Freq Display + Mode + Steps + Slider + Squelch)
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Text(String(format: "%.4f MHz", Double(dataEngine.cwFreqHz) / 1_000_000.0))
                        .font(.system(size: 32, weight: .light, design: .monospaced))
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        Picker("モード", selection: Binding(
                            get: { dataEngine.cwRxMode },
                            set: { dataEngine.updateCwRxMode($0) }
                        )) {
                            ForEach(CwRxMode.allCases) { m in
                                Text(m.displayName).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 490)

                        Toggle("デジタル自動識別 (AUTO: NFM / C4FM / D-STAR DV)", isOn: Binding(
                            get: { dataEngine.cwAutoDigital },
                            set: { dataEngine.updateCwAutoDigital($0) }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .help("NFM 受信中に D-STAR DV や C4FM (YSF) の同期信号を自動検出し、データ復号および外部 libmbe 導入時の音声復号へ自動切替します。")
                    }
                }

                // Step selector row (including 20 kHz & 10 kHz for 430 MHz FM, 100 Hz–5 kHz for CW/SSB)
                HStack(spacing: 5) {
                    Text("ステップ")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    let stepChoices: [(label: String, hz: UInt32)] = [
                        ("100 Hz", 100),
                        ("500 Hz", 500),
                        ("1 kHz", 1_000),
                        ("5 kHz", 5_000),
                        ("10 kHz", 10_000),
                        ("12.5 kHz", 12_500),
                        ("20 kHz", 20_000),
                        ("25 kHz", 25_000),
                    ]
                    ForEach(stepChoices, id: \.hz) { choice in
                        if dataEngine.cwStepHz == choice.hz {
                            Button(choice.label) {
                                dataEngine.cwStepHz = choice.hz
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button(choice.label) {
                                dataEngine.cwStepHz = choice.hz
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    }
                    Spacer()
                }

                // Dynamic step buttons + direct input
                HStack(spacing: 6) {
                    let s1 = Int64(max(100, dataEngine.cwStepHz))
                    let s10 = s1 * 10
                    Button("-\(formatStep(s10))") {
                        cwApplyFreq(UInt32(max(100_000, Int64(dataEngine.cwFreqHz) - s10)))
                    }
                    .controlSize(.small)
                    Button("-\(formatStep(s1))") {
                        cwApplyFreq(UInt32(max(100_000, Int64(dataEngine.cwFreqHz) - s1)))
                    }
                    .controlSize(.small)
                    TextField("MHz", text: $ui.cwFreqText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 96)
                        .multilineTextAlignment(.center)
                        .onSubmit {
                            if let mhz = Double(ui.cwFreqText), mhz >= 0.1 && mhz <= 1700 {
                                cwApplyFreq(UInt32((mhz * 1_000_000.0).rounded()))
                            }
                        }
                    Button("移動") {
                        if let mhz = Double(ui.cwFreqText), mhz >= 0.1 && mhz <= 1700 {
                            cwApplyFreq(UInt32((mhz * 1_000_000.0).rounded()))
                        }
                    }
                    .controlSize(.small)
                    Button("HOME") {
                        if let band = cwSelectedBand {
                            cwApplyFreq(band.freqHz)
                        } else if let first = dataEngine.cwBands.first(where: { $0.id == "70cm-fm" }) ?? dataEngine.cwBands.first {
                            ui.cwFreqText = String(format: "%.4f", Double(first.freqHz) / 1_000_000.0)
                            dataEngine.selectCwBand(first)
                        }
                    }
                    .controlSize(.small)
                    .help("選択中バンドの初期周波数へ戻る")
                    Button("+\(formatStep(s1))") {
                        cwApplyFreq(UInt32(max(100_000, Int64(dataEngine.cwFreqHz) + s1)))
                    }
                    .controlSize(.small)
                    Button("+\(formatStep(s10))") {
                        cwApplyFreq(UInt32(max(100_000, Int64(dataEngine.cwFreqHz) + s10)))
                    }
                    .controlSize(.small)
                    Spacer()
                }

                // Band tuning slider + frequency scale guide
                let bandMin = Double(cwSelectedBand?.minFreqHz ?? (dataEngine.cwFreqHz > 200_000 ? dataEngine.cwFreqHz - 200_000 : 100_000))
                let bandMax = Double(cwSelectedBand?.maxFreqHz ?? (dataEngine.cwFreqHz + 200_000))
                let sliderMax = max(bandMin + 10_000, bandMax)
                VStack(spacing: 2) {
                    Slider(
                        value: Binding(
                            get: { Double(dataEngine.cwFreqHz) },
                            set: { v in
                                let snap = Double(max(100, dataEngine.cwStepHz))
                                let f = UInt32((v / snap).rounded() * snap)
                                cwApplyFreq(f)
                            }
                        ),
                        in: bandMin...sliderMax
                    )
                    FrequencyScaleBar(
                        ticks: FrequencyScaleGenerator.bandTicks(minHz: bandMin, maxHz: sliderMax, unit: .mhz),
                        minHz: bandMin,
                        maxHz: sliderMax,
                        unitSuffix: "MHz",
                        homeFreqHz: cwSelectedBand.map { Double($0.freqHz) },
                        onSelectFreq: { f in
                            cwApplyFreq(f)
                        }
                    )
                }

                // Squelch bar + live channel signal level
                HStack(spacing: 10) {
                    Text("スケルチ (SQL)")
                        .font(.caption.bold())
                    Slider(
                        value: Binding(
                            get: { Double(dataEngine.cwSquelchDbfs) },
                            set: { dataEngine.updateCwSquelch(Float($0)) }
                        ),
                        in: -100...(-20)
                    )
                    .frame(maxWidth: 260)
                    Text(dataEngine.cwSquelchDbfs <= -99 ? "OFF" : String(format: "%.0f dBFS", dataEngine.cwSquelchDbfs))
                        .font(.caption2.monospacedDigit())
                        .frame(width: 64, alignment: .trailing)
                    lockBadge(dataEngine.cwSquelchOpen ? "SQL OPEN" : "SQL CLOSED", active: dataEngine.cwSquelchOpen)
                        .frame(width: 86)
                    Spacer()
                    Text(String(format: "CH %+5.1f dBFS", dataEngine.cwChannelDbfs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 96, alignment: .trailing)
                }
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))

            // Row 3: Stacked Spectrum Histogram + Click-to-tune RF Waterfall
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
                        Picker("レンジ", selection: $dataEngine.cwWaterfallSpanHz) {
                            Text("±12k").tag(Float(24_000))
                            Text("±25k").tag(Float(50_000))
                            Text("±50k").tag(Float(100_000))
                            Text("±100k").tag(Float(200_000))
                            Text("±128k").tag(Float(256_000))
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 265)
                        .controlSize(.small)
                        Button("PNG保存") { dataEngine.saveCwWaterfallPNG() }
                            .controlSize(.small)
                            .disabled(dataEngine.cwWaterfallImage == nil)
                        Button("CLEAR") { dataEngine.clearCwWaterfall() }
                            .controlSize(.small)
                            .disabled(dataEngine.cwWaterfallImage == nil)
                    }

                    RfStackedAnalyzerView(
                        displayMode: dataEngine.rfDisplayMode,
                        bins: dataEngine.spectrum,
                        waterfallImage: dataEngine.cwWaterfallImage,
                        displayCenterHz: dataEngine.cwDisplayCenterHz,
                        tunedFreqHz: dataEngine.cwFreqHz,
                        spanHz: dataEngine.cwWaterfallSpanHz
                    ) { clickedHz in
                        let fineSnap: Double
                        switch dataEngine.cwRxMode {
                        case .cwUsb, .usb, .lsb: fineSnap = 100
                        case .am, .nfm, .c4fm, .dv: fineSnap = 1_000
                        case .wfm: fineSnap = 10_000
                        }
                        let snapped = UInt32((Double(clickedHz) / fineSnap).rounded() * fineSnap)
                        cwApplyFreq(snapped)
                    }
                }
            }

            // Row 4: CW Morse Decoder Section (shown in CW (USB) mode)
            if dataEngine.cwRxMode == .cwUsb {
                HStack(spacing: 12) {
                    lockBadge("KEY", active: dataEngine.cwStatus.keyDown)
                    statPill("速度", String(format: "%.1f WPM", dataEngine.cwStatus.wpm))
                    statPill("トーン", String(format: "%.0f Hz", dataEngine.cwStatus.toneHz))
                    statPill("SNR", String(format: "%.1f dB", dataEngine.cwStatus.snrDb))
                    statPill("文字数", "\(dataEngine.cwStatus.charsDecoded)")
                    Spacer()
                    Toggle("自動追従", isOn: Binding(
                        get: { dataEngine.cwAutoTrack },
                        set: { dataEngine.updateCwConfig(autoTrack: $0) }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    Toggle("和文モールス", isOn: Binding(
                        get: { dataEngine.cwJapaneseWabun },
                        set: { dataEngine.updateCwConfig(japaneseWabun: $0) }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                }

                HStack(spacing: 16) {
                    HStack {
                        Text("ピッチ").font(.caption)
                        Slider(
                            value: Binding(
                                get: { Double(dataEngine.cwToneHz) },
                                set: { dataEngine.updateCwConfig(toneHz: Float($0)) }
                            ),
                            in: 300...1200
                        )
                        Text(String(format: "%.0f Hz", dataEngine.cwToneHz))
                            .font(.caption2.monospacedDigit())
                            .frame(width: 52, alignment: .trailing)
                    }
                    Picker("帯域", selection: Binding(
                        get: { Int(dataEngine.cwBandwidthHz.rounded()) },
                        set: { dataEngine.updateCwConfig(bandwidthHz: Float($0)) }
                    )) {
                        Text("80 Hz").tag(80)
                        Text("150 Hz").tag(150)
                        Text("250 Hz").tag(250)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }

                GroupBox("音声スペクトラム (200–2600 Hz・クリックでトーン選択)") {
                    CwSpectrumBar(
                        bins: dataEngine.cwAudioSpectrum,
                        selectedToneHz: dataEngine.cwStatus.toneHz
                    ) { freq in
                        dataEngine.updateCwConfig(toneHz: freq)
                    }
                    .frame(height: 95)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("リアルタイム復号テキスト")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("TXT保存") { dataEngine.saveCwText() }
                                .controlSize(.small)
                                .disabled(dataEngine.cwLiveText.isEmpty)
                            Button("CLEAR") { dataEngine.clearCwLog() }
                                .controlSize(.small)
                                .disabled(dataEngine.cwLiveText.isEmpty)
                        }
                        ScrollView {
                            Text(dataEngine.cwLiveText.isEmpty ? "モールス信号待機中 (欧文 / 和文)..." : dataEngine.cwLiveText)
                                .font(.system(size: 16, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(minHeight: 160, maxHeight: 260)
                    }
                }
            } else if dataEngine.cwRxMode == .dv || dataEngine.cwRxMode == .c4fm || (dataEngine.cwRxMode == .nfm && dataEngine.cwAutoDigital) {
                amateurDigitalPanel
            } else {
                advisory(
                    icon: "speaker.wave.2.fill",
                    color: .blue,
                    text: "\(dataEngine.cwRxMode.displayName) アマチュア帯受信モード：上のバー右端のミュート解除（スピーカーアイコン）を ON にすると復調音声をモニターできます。CW 文字復号を使う場合はモードを「CW」に切り替えてください。"
                )
            }
        }
    }

    private var amateurDigitalPanel: some View {
        let dig = dataEngine.amateurDigital
        let isDv = (dataEngine.cwRxMode == .dv) || (dig.detectedMode == 1)
        let isC4fm = (dataEngine.cwRxMode == .c4fm) || (dig.detectedMode == 2)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                let badgeColor: Color = dig.detectedMode == 1 ? .blue : (dig.detectedMode == 2 ? .orange : .secondary)
                Text(dig.detectedModeLabel)
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badgeColor, in: Capsule())

                if dig.mbeAvailable {
                    Text("音声復号: libmbe 有効 (\(dig.mbeVersion))")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green, in: Capsule())
                        .help("読込済み: \(dig.mbePath)")
                } else {
                    Text("データ復号のみ (libmbe 未導入)")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                        .help("音声合成には外部 libmbe.dylib を ~/Library/Application Support/SDR-Master/lib/ または /opt/homebrew/lib/ に配置してください。")
                }

                Spacer()

                Button("libmbe 再検出") {
                    dataEngine.reloadMbeLibrary()
                }
                .controlSize(.small)

                Button("保存") {
                    dataEngine.saveAmateurDigitalLog()
                }
                .controlSize(.small)
                .disabled(dataEngine.amateurDigitalEvents.isEmpty)

                Button("CLEAR") {
                    dataEngine.clearAmateurDigitalLog()
                }
                .controlSize(.small)
                .disabled(dataEngine.amateurDigitalEvents.isEmpty && dig.dvMyCall.isEmpty && dig.ysfSrc.isEmpty)
            }

            if isC4fm {
                GroupBox("C4FM (YSF) デコード情報") {
                    HStack(spacing: 12) {
                        statPill("種別", dig.ysfDtLabel)
                        statPill("DG-ID", "\(dig.ysfDgId)")
                        statPill("SRC", dig.ysfSrc.isEmpty ? "-" : dig.ysfSrc)
                        statPill("DEST", dig.ysfDest.isEmpty ? "-" : dig.ysfDest)
                        statPill("DL", dig.ysfDownlink.isEmpty ? "-" : dig.ysfDownlink)
                        if !dig.ysfUplink.isEmpty {
                            statPill("UL", dig.ysfUplink)
                        }
                        if dig.ysfHasGps {
                            statPill("GPS", String(format: "%.4f, %.4f", dig.ysfLatDeg, dig.ysfLonDeg))
                        }
                        statPill("音声F", "\(dig.ysfVoiceFrames)")
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }

            if isDv {
                GroupBox("D-STAR DV デコード情報") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            statPill("MY", dig.dvMyCall.isEmpty ? "-" : dig.dvMyCall)
                            statPill("YOUR", dig.dvYourCall.isEmpty ? "-" : dig.dvYourCall)
                            statPill("RPT1", dig.dvRpt1.isEmpty ? "-" : dig.dvRpt1)
                            statPill("RPT2", dig.dvRpt2.isEmpty ? "-" : dig.dvRpt2)
                            statPill("音声F", "\(dig.dvVoiceFrames)")
                            Spacer()
                        }
                        if !dig.dvMessage.isEmpty || dig.dvHasGps {
                            HStack(spacing: 12) {
                                if !dig.dvMessage.isEmpty {
                                    statPill("MSG", dig.dvMessage)
                                }
                                if dig.dvHasGps {
                                    statPill("GPS", String(format: "%.4f, %.4f", dig.dvLatDeg, dig.dvLonDeg))
                                }
                                Spacer()
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("デジタル受信イベントログ (\(dataEngine.amateurDigitalEvents.count) 件)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    if dataEngine.amateurDigitalEvents.isEmpty {
                        Text(dataEngine.cwRxMode == .nfm
                             ? "NFM 受信中 — C4FM (YSF) または D-STAR DV 信号を検出すると自動で切り替わり、コールサイン・DG-ID・GPS・メッセージ等を表示します。"
                             : "デジタル信号待機中 — フレーム同期を検出するとデコード結果を表示します。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                ForEach(dataEngine.amateurDigitalEvents.prefix(50)) { ev in
                                    HStack(spacing: 8) {
                                        Text(timeString(ev.timestamp))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text(ev.protocolName)
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(ev.protocolName == "DV" ? Color.blue : Color.orange, in: Capsule())
                                        Text(ev.kind)
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.secondary.opacity(0.18), in: Capsule())
                                        Text(ev.callsign)
                                            .font(.caption.monospaced().bold())
                                        Text(ev.detail)
                                            .font(.caption.monospaced())
                                            .textSelection(.enabled)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                }
                            }
                        }
                        .frame(minHeight: 80, maxHeight: 160)
                    }
                }
            }
        }
    }

    // MARK: - Radiosonde View

    private var sondeView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(DataFreqPreset.sondePresets) { p in
                    Button(p.label) {
                        dataEngine.sondeFreqHz = p.freqHz
                        ui.sondeFreqText = String(format: "%.3f", Double(p.freqHz) / 1_000_000.0)
                        if dataEngine.isRunning { dataEngine.start(mode: .sonde) }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                TextField("MHz", text: $ui.sondeFreqText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 82)
                    .onSubmit {
                        if let mhz = Double(ui.sondeFreqText), mhz >= 390 && mhz <= 410 {
                            dataEngine.sondeFreqHz = UInt32((mhz * 1_000_000.0).rounded())
                            if dataEngine.isRunning { dataEngine.start(mode: .sonde) }
                        }
                    }
                Spacer()
                Button("TXT保存") { dataEngine.saveSondeText() }
                    .controlSize(.small)
                    .disabled(dataEngine.sondeReadings.isEmpty)
                Button("CLEAR") { dataEngine.clearCurrentModeData() }
                    .controlSize(.small)
                    .disabled(dataEngine.sondeReadings.isEmpty)
            }

            dataRfAnalyzerBox

            if dataEngine.sondeReadings.isEmpty {
                ContentUnavailableView(
                    "気象バルーン信号待機中",
                    systemImage: "balloon",
                    description: Text("毎日 9時 / 21時 JST 前後に放球される RS41 / iMS-100 のテレメトリを自動判定します。")
                )
                .frame(minHeight: 220)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(dataEngine.sondeReadings) { s in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(s.sondeType)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.blue, in: Capsule())
                                Text(s.serial)
                                    .font(.headline.monospaced())
                                Text("#\(s.frameNumber)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if s.batteryV > 0 {
                                    Text(String(format: "%.1f V", s.batteryV))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if s.hasGps {
                                HStack(spacing: 18) {
                                    Text(String(format: "高度 %.0f m", s.altitudeM)).font(.callout.bold().monospacedDigit())
                                    Text(String(format: "%.4f, %.4f", s.latitude, s.longitude)).font(.caption.monospacedDigit())
                                    Text(String(format: "水平 %.1f m/s", s.speedMs)).font(.caption.monospacedDigit())
                                    Text(String(format: "昇降 %+.1f m/s", s.climbMs)).font(.caption.monospacedDigit())
                                }
                            }
                        }
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    // MARK: - METEOR-M LRPT View

    private var meteorView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(DataFreqPreset.meteorPresets) { p in
                    Button(p.label) {
                        dataEngine.meteorFreqHz = p.freqHz
                        if dataEngine.isRunning { dataEngine.start(mode: .meteor) }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                Spacer()
            }

            HStack(spacing: 12) {
                lockBadge("PLL", active: dataEngine.meteorTelemetry.pllLocked)
                lockBadge("SYNC", active: dataEngine.meteorTelemetry.syncLocked)
                statPill("CADU", "\(dataEngine.meteorTelemetry.caduCount)")
                statPill("RS OK", "\(dataEngine.meteorTelemetry.rsOk)")
                statPill("ライン", "\(dataEngine.meteorTelemetry.linesDecoded)")
                statPill("CFO", String(format: "%.0f Hz", dataEngine.meteorTelemetry.cfoHz))
                Spacer()
            }

            HStack(spacing: 12) {
                ConstellationCanvas(points: dataEngine.meteorTelemetry.constellation)
                    .frame(width: 170, height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 8) {
                    statCard("CADU フレーム", "\(dataEngine.meteorTelemetry.caduCount)")
                    statCard("RS OK / ERR", "\(dataEngine.meteorTelemetry.rsOk) / \(dataEngine.meteorTelemetry.rsErr)")
                    statCard("受信ライン", "\(dataEngine.meteorTelemetry.linesDecoded)")
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            dataRfAnalyzerBox

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("衛星画像プレビュー (1568 px)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("PNG保存") { dataEngine.saveMeteorPNG() }
                            .controlSize(.small)
                            .disabled(dataEngine.meteorImage == nil)
                        Button("CLEAR") { dataEngine.clearCurrentModeData() }
                            .controlSize(.small)
                            .disabled(dataEngine.meteorImage == nil)
                    }
                    if let img = dataEngine.meteorImage {
                        Image(decorative: img, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        Text("METEOR-M2-3 / M2-4 の上空通過時に 72 kbps QPSK 信号から雲画像が描画されます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    }
                }
            }
        }
    }

    // MARK: - JMH WEFAX View

    private var wefaxView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(DataFreqPreset.wefaxPresets) { p in
                    Button(p.label) {
                        dataEngine.wefaxFreqHz = p.freqHz
                        if dataEngine.isRunning { dataEngine.start(mode: .wefax) }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button("手動開始") { dataEngine.wefaxForceStart() }
                    .controlSize(.small)
                Button("手動停止") { dataEngine.wefaxForceStop() }
                    .controlSize(.small)
            }

            HStack(spacing: 12) {
                lockBadge(dataEngine.wefaxStatus.stateLabel, active: dataEngine.wefaxStatus.isReceivingImage)
                statPill("ライン", "\(dataEngine.wefaxStatus.linesReceived)")
                statPill("APT 300Hz", String(format: "%.2f", dataEngine.wefaxStatus.apt300Level))
                statPill("APT 450Hz", String(format: "%.2f", dataEngine.wefaxStatus.apt450Level))
                Spacer()
            }

            HStack(spacing: 18) {
                HStack {
                    Text("位相").font(.caption)
                    Slider(
                        value: Binding(
                            get: { Double(dataEngine.wefaxPhaseOffsetPx) },
                            set: { dataEngine.updateWefaxConfig(slantPpm: dataEngine.wefaxSlantPpm, phaseOffsetPx: Int($0.rounded())) }
                        ),
                        in: -900...900
                    )
                    Text("\(dataEngine.wefaxPhaseOffsetPx) px")
                        .font(.caption2.monospacedDigit())
                        .frame(width: 56, alignment: .trailing)
                }
                HStack {
                    Text("傾き").font(.caption)
                    Slider(
                        value: Binding(
                            get: { Double(dataEngine.wefaxSlantPpm) },
                            set: { dataEngine.updateWefaxConfig(slantPpm: Float($0), phaseOffsetPx: dataEngine.wefaxPhaseOffsetPx) }
                        ),
                        in: -2000...2000
                    )
                    Text(String(format: "%.0f ppm", dataEngine.wefaxSlantPpm))
                        .font(.caption2.monospacedDigit())
                        .frame(width: 64, alignment: .trailing)
                }
            }

            dataRfAnalyzerBox

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("気象FAX 受信画像 (IOC 576 / LPM 120)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("PNG保存") { dataEngine.saveWefaxPNG() }
                            .controlSize(.small)
                            .disabled(dataEngine.wefaxImage == nil)
                        Button("CLEAR") { dataEngine.clearCurrentModeData() }
                            .controlSize(.small)
                            .disabled(dataEngine.wefaxImage == nil)
                    }
                    if let img = dataEngine.wefaxImage {
                        Image(decorative: img, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        Text("APT スタートトーン (300 Hz) を検出すると自動で天気図を描画開始します。「手動開始」で即時描画も可能です。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
            }
        }
    }

    // MARK: - NAVTEX View

    private var navtexView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(DataFreqPreset.navtexPresets) { p in
                    Button(p.label) {
                        dataEngine.navtexFreqHz = p.freqHz
                        dataEngine.updateNavtexConfig(invert: dataEngine.navtexInvert, japanese: p.isJapanese)
                        if dataEngine.isRunning { dataEngine.start(mode: .navtex) }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                Toggle("極性反転", isOn: Binding(
                    get: { dataEngine.navtexInvert },
                    set: { dataEngine.updateNavtexConfig(invert: $0, japanese: dataEngine.navtexJapanese) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)
                Spacer()
                lockBadge("SYNC", active: dataEngine.navtexSynced)
                statPill("FEC修復", "\(dataEngine.navtexFecRepaired)")
            }

            dataRfAnalyzerBox

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("ライブ受信テキスト (SITOR-B 100 baud)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("TXT保存") { dataEngine.saveNavtexText() }
                            .controlSize(.small)
                            .disabled(dataEngine.navtexLiveText.isEmpty)
                        Button("CLEAR") { dataEngine.clearNavtexLog() }
                            .controlSize(.small)
                            .disabled(dataEngine.navtexLiveText.isEmpty && dataEngine.navtexMessages.isEmpty)
                    }
                    ScrollView {
                        Text(dataEngine.navtexLiveText.isEmpty ? "受信待機中 (ZCZC ... NNNN)..." : dataEngine.navtexLiveText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(6)
                    }
                    .frame(minHeight: 160, maxHeight: 240)
                }
            }

            if !dataEngine.navtexMessages.isEmpty {
                GroupBox("抽出された警報・通報 (\(dataEngine.navtexMessages.count) 件)") {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(dataEngine.navtexMessages) { msg in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(msg.headerCode)
                                        .font(.caption.monospaced().bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                                    Text("\(msg.stationName) · \(msg.subjectName)")
                                        .font(.caption.bold())
                                    Spacer()
                                    Text(timeString(msg.receivedAt))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text(msg.body)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                            .padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func statCard(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private func statPill(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption2.bold().monospacedDigit())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.secondary.opacity(0.12), in: Capsule())
    }

    private func lockBadge(_ label: String, active: Bool) -> some View {
        Text(label)
            .font(.caption2.bold())
            .foregroundStyle(active ? .white : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(active ? Color.green : Color.secondary.opacity(0.18), in: Capsule())
    }

    private func timeString(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df.string(from: date)
    }

    private func formatStep(_ hz: Int64) -> String {
        if hz >= 1000 {
            if hz % 1000 == 0 {
                return "\(hz / 1000)k"
            }
            return String(format: "%.1fk", Double(hz) / 1000.0)
        }
        return "\(hz)"
    }

    private func utcTimeString(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        df.timeZone = TimeZone(secondsFromGMT: 0)
        return df.string(from: date)
    }
}

private struct ConstellationCanvas: View {
    let points: [CGPoint]

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.05, green: 0.08, blue: 0.13)))
            let cx = size.width / 2
            let cy = size.height / 2
            var axes = Path()
            axes.move(to: CGPoint(x: 0, y: cy))
            axes.addLine(to: CGPoint(x: size.width, y: cy))
            axes.move(to: CGPoint(x: cx, y: 0))
            axes.addLine(to: CGPoint(x: cx, y: size.height))
            ctx.stroke(axes, with: .color(.white.opacity(0.15)), lineWidth: 1)

            for p in points {
                let px = cx + p.x * (size.width * 0.34)
                let py = cy - p.y * (size.height * 0.34)
                ctx.fill(Path(ellipseIn: CGRect(x: px - 1.5, y: py - 1.5, width: 3, height: 3)),
                         with: .color(Color.cyan.opacity(0.75)))
            }
        }
    }
}

struct DataRfAnalyzerBox: View {
    @ObservedObject var dataEngine: DataDecoderEngine

    var body: some View {
        GroupBox {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text("RF 表示（ヒストグラム / ウォーターフォール）")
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
                    Button("PNG保存") { dataEngine.saveDataWaterfallPNG() }
                        .controlSize(.small)
                        .disabled(dataEngine.dataWaterfallImage == nil)
                    Button("CLEAR") { dataEngine.clearDataWaterfall() }
                        .controlSize(.small)
                        .disabled(dataEngine.dataWaterfallImage == nil && dataEngine.spectrum.allSatisfy { $0 <= -89.5 })
                }

                RfStackedAnalyzerView(
                    displayMode: dataEngine.rfDisplayMode,
                    bins: dataEngine.spectrum,
                    waterfallImage: dataEngine.dataWaterfallImage,
                    displayCenterHz: dataEngine.dataRfDisplayCenterHz,
                    tunedFreqHz: dataEngine.dataRfTunedFreqHz,
                    spanHz: dataEngine.dataRfSpanHz
                )
            }
        }
    }
}

private struct CwSpectrumBar: View {
    let bins: [Float]
    let selectedToneHz: Float
    let onSelectTone: (Float) -> Void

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
                ctx.fill(fill, with: .color(Color.green.opacity(0.20)))
                ctx.stroke(line, with: .color(Color.green), lineWidth: 1.4)

                // Draw marker line for selected CW tone (200..2600 Hz)
                let frac = CGFloat(max(0, min(1, (selectedToneHz - 200.0) / 2400.0)))
                let tx = size.width * frac
                var marker = Path()
                marker.move(to: CGPoint(x: tx, y: 0))
                marker.addLine(to: CGPoint(x: tx, y: size.height))
                ctx.stroke(marker, with: .color(Color.yellow.opacity(0.85)), lineWidth: 1.8)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let frac = max(0, min(1, value.location.x / max(geo.size.width, 1)))
                        let hz = Float(200.0 + Double(frac) * 2400.0)
                        onSelectTone(hz)
                    }
            )
        }
    }
}
