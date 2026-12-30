import AppKit
import SDRMasterCore
import SwiftUI

private final class ContentUIState: ObservableObject {
    @Published var manualChannelText: String = "27"
    @Published var showScanSheet: Bool = false
    @Published var showEpgSheet: Bool = false
    @Published var showReservationSheet: Bool = false
    @Published var volume: Double = 0.85
    @Published var isMuted: Bool = false
}

struct ContentView: View {
    @ObservedObject var engine: ReceiverEngine
    @ObservedObject var dataEngine: DataDecoderEngine
    let audioEngine: AudioOutputEngine
    let videoCanvas: VideoCanvasNSView

    @StateObject private var ui = ContentUIState()

    var body: some View {
        VStack(spacing: 0) {
            if !engine.headlessRecordings.isEmpty || !engine.headlessRadioRecordings.isEmpty {
                HeadlessRecordingBanner(engine: engine)
            }
            Group {
                switch engine.appMode {
                case .radio:
                    RadioView(engine: engine, audioEngine: audioEngine)
                case .tv:
                    FixedSidebarSplitView {
                        sidebar
                    } detail: {
                        mainStage
                    }
                case .data:
                    DataStudioView(engine: engine, dataEngine: dataEngine, audioEngine: audioEngine, section: .data)
                case .amateur:
                    DataStudioView(engine: engine, dataEngine: dataEngine, audioEngine: audioEngine, section: .amateur)
                case .other:
                    DataStudioView(engine: engine, dataEngine: dataEngine, audioEngine: audioEngine, section: .other)
                }
            }
        }
        .navigationTitle("")
        .sheet(isPresented: $ui.showScanSheet) {
            ChannelScanSheet(engine: engine)
        }
        .sheet(isPresented: $ui.showEpgSheet) {
            EpgSheetView(engine: engine, audioEngine: audioEngine, videoCanvas: videoCanvas)
        }
        .sheet(isPresented: $ui.showReservationSheet) {
            ReservationSheetView(engine: engine)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("モード", selection: Binding(
                    get: { engine.appMode },
                    set: { m in
                        audioEngine.stop()
                        videoCanvas.render(nil)
                        if m == .data {
                            dataEngine.switchSection(.data)
                        } else if m == .amateur {
                            dataEngine.switchSection(.amateur)
                        } else if m == .other {
                            dataEngine.switchSection(.other)
                        } else if engine.devices.count <= 1 && dataEngine.isRunning {
                            dataEngine.stop()
                        }
                        engine.switchMode(m)
                    }
                )) {
                    ForEach(AppMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 455)
            }
            ToolbarItem(placement: .primaryAction) {
                SdrFourSlotStatusStrip(engine: engine, dataEngine: dataEngine)
            }
        }
        .onAppear {
            audioEngine.volume = Float(ui.volume)
            audioEngine.isMuted = ui.isMuted
        }
        .onChange(of: ui.volume) { _, v in
            audioEngine.volume = Float(v)
        }
        .onChange(of: ui.isMuted) { _, m in
            audioEngine.isMuted = m
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            // Manual UHF tune bar
            SidebarHeaderBar {
                Text("UHF")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                TextField("13-52", text: $ui.manualChannelText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                    .onSubmit { tuneManual() }
                Text("ch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("選局") { tuneManual() }
                    .controlSize(.small)
            }

            Divider()

            if engine.channels.isEmpty {
                ContentUnavailableView(
                    "チャンネル未登録",
                    systemImage: "tv",
                    description: Text("「スキャン」または上の UHF 番号で選局してください。")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(selection: Binding(
                    get: { engine.currentChannel },
                    set: { ch in
                        if let ch {
                            ui.manualChannelText = "\(ch)"
                            audioEngine.reset()
                            videoCanvas.render(nil)
                            engine.tune(channel: ch)
                        }
                    }
                )) {
                    ForEach(engine.channels) { entry in
                        HStack(spacing: 8) {
                            Text("\(entry.uhfChannel)")
                                .font(.callout.monospacedDigit().bold())
                                .frame(width: 26, alignment: .center)
                                .padding(.vertical, 2)
                                .background(
                                    engine.currentChannel == entry.uhfChannel && engine.isReceiving
                                        ? Color.accentColor.opacity(0.2)
                                        : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.displayName)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                if !entry.lastProgramTitle.isEmpty {
                                    Text(entry.lastProgramTitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if engine.currentChannel == entry.uhfChannel && engine.isReceiving {
                                Circle()
                                    .fill(engine.telemetry.tsLocked ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .tag(entry.uhfChannel)
                        .contextMenu {
                            Button("視聴せず録画（ヘッドレス）") {
                                engine.startHeadlessRecording(
                                    channel: entry.uhfChannel,
                                    stationName: entry.displayName,
                                    programTitle: entry.lastProgramTitle
                                )
                            }
                            Divider()
                            Button("削除", role: .destructive) {
                                engine.removeChannel(entry.uhfChannel)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }

            Divider()

            VStack(spacing: 8) {
                Button {
                    ui.showScanSheet = true
                } label: {
                    Label("チャンネルスキャン", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)

                Button {
                    ui.showReservationSheet = true
                } label: {
                    let activeCount = engine.reservations.filter { $0.status == .scheduled || $0.status == .preTuning || $0.status == .recording }.count
                    Label(
                        activeCount > 0 ? "録画設定 (\(activeCount))" : "録画設定",
                        systemImage: activeCount > 0 ? "clock.badge.fill" : "clock"
                    )
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
                .keyboardShortcut("t", modifiers: .command)

                Button {
                    let dir = engine.settings.recordingDirectoryURL
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                } label: {
                    Label("録画フォルダを開く", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            }
            .padding(10)
        }
    }

    private var mainStage: some View {
        VStack(spacing: 0) {
            // Unified top transport bar
            transportBar

            Divider()

            // Video viewport + overlays
            ZStack {
                Color.black
                VideoDisplayView(canvas: videoCanvas)

                if !engine.isReceiving || engine.videoSize == .zero {
                    VStack(spacing: 12) {
                        Image(systemName: engine.isReceiving ? "antenna.radiowaves.left.and.right" : "tv")
                            .font(.system(size: 46))
                            .foregroundStyle(.white.opacity(0.65))
                        Text(engine.statusMessage)
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.9))
                        if engine.isReceiving && !engine.telemetry.ofdmLocked {
                            Text("アンテナ接続やゲイン設定（Settings）を確認してください")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .padding(24)
                }

                // Top-left recording badge
                if engine.recordingState.isRecording {
                    VStack {
                        HStack {
                            RecordingBadge(state: engine.recordingState)
                            Spacer()
                        }
                        .padding(12)
                        Spacer()
                    }
                }

                // ARIB STD-B24 caption overlay
                if engine.settings.showCaptions, let cap = engine.currentCaption, !cap.styledLines.isEmpty {
                    VStack {
                        Spacer()
                        VStack(spacing: 2) {
                            ForEach(Array(cap.styledLines.enumerated()), id: \.offset) { _, line in
                                Text(line.text)
                                    .font(.system(size: engine.settings.captionFontSize, weight: .semibold))
                                    .foregroundStyle(aribColor(line.colorIndex))
                                    .shadow(color: .black, radius: 2, x: 0, y: 1)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, 18)
                        .padding(.horizontal, 24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            Divider()

            // EPG + Signal telemetry panel
            VStack(alignment: .leading, spacing: 6) {
                epgBar
                SignalTelemetryView(telemetry: engine.telemetry)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private var transportBar: some View {
        UnifiedTopControlBar(
            title: engine.metadata.serviceName.isEmpty
                ? (engine.currentChannel.map { "ワンセグ ch\($0)" } ?? "ワンセグ")
                : engine.metadata.serviceName,
            subtitle: engine.statusMessage,
            isReceiving: engine.isReceiving,
            onToggleReceive: {
                if engine.isReceiving {
                    audioEngine.stop()
                    videoCanvas.render(nil)
                    engine.stopReceiving()
                } else {
                    tuneManual()
                }
            },
            recordTitle: engine.recordingState.isRecording
                ? String(format: "停止 (%.1f MB)", Double(engine.recordingState.bytesWritten) / 1_048_576.0)
                : "録画 (\(engine.settings.recordingFormat.rawValue.uppercased()))",
            isRecording: engine.recordingState.isRecording,
            recordDisabled: !engine.isReceiving || !engine.telemetry.tsLocked,
            recordHelp: "ワンセグ録画の開始/停止 (⌘R)",
            onToggleRecord: {
                engine.toggleRecording()
            },
            revealPath: engine.lastRecordedURL?.path,
            activeDeviceIndex: engine.activeDeviceIndex,
            activeDeviceIsBlogV4: engine.activeDeviceIsBlogV4,
            activeDeviceTooltip: engine.activeDeviceIndex.map { "SDR #\($0): \(engine.activeDeviceLabel)" } ?? "SDR 待機中",
            signalDbfs: engine.telemetry.signalLevelDbfs,
            snrDb: engine.telemetry.snrDb,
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
                    : (!engine.settings.selectedDeviceKey.isEmpty
                        ? engine.settings.selectedDeviceKey
                        : (engine.devices.first?.selectionKey ?? ""))
                let label = !engine.activeDeviceLabel.isEmpty
                    ? engine.activeDeviceLabel
                    : (engine.devices.first(where: { $0.selectionKey == targetKey })?.displayLabel ?? "未接続")
                let refHz = engine.currentChannel.map {
                    UInt32((ChannelEntry(uhfChannel: $0).frequencyMHz * 1_000_000.0).rounded())
                } ?? 500_000_000
                return TopBarRfControl(
                    deviceKey: targetKey,
                    deviceLabel: label,
                    refFreqHz: refHz,
                    isRunning: engine.isReceiving,
                    effectiveGainTenthDb: engine.activeEffectiveGainTenthDb,
                    profile: engine.settings.rfProfile(forKey: targetKey),
                    onUpdateProfile: { engine.updateRfProfile($0, forKey: targetKey) }
                )
            }()
        )
    }

    private var epgBar: some View {
        VStack(alignment: .leading, spacing: 3) {
            // Row 1: Station name + channel badge + video display controls
            HStack(spacing: 8) {
                Text(engine.metadata.serviceName.isEmpty
                     ? (engine.currentChannel.map { "UHF \($0)ch" } ?? "未選局")
                     : engine.metadata.serviceName)
                    .font(.callout.bold())
                    .lineLimit(1)
                if let ch = engine.currentChannel {
                    Text("ch\(ch)")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }

                Spacer(minLength: 8)

                Text(engine.outputFps > 0 ? String(format: "%.0f fps", engine.outputFps) : "")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)

                Picker("補間", selection: Binding(
                    get: { min(max(engine.settings.videoInterpMode, 0), 1) },
                    set: { engine.setVideoInterpMode($0) }
                )) {
                    Text("15p").tag(0)
                    Text("30p").tag(1)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 78)
                .help("滑らか表示（フレーム補間: 15/30 fps）")

                Toggle(isOn: Binding(
                    get: { engine.settings.showCaptions },
                    set: { val in
                        var s = engine.settings
                        s.showCaptions = val
                        engine.applySettings(s)
                    }
                )) {
                    Label("字幕", systemImage: "captions.bubble")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .keyboardShortcut("k", modifiers: .command)

                Button("EPG") {
                    ui.showEpgSheet = true
                }
                .controlSize(.small)
                .keyboardShortcut("e", modifiers: .command)
                .help("番組表 (EPG) を開く")
            }

            // Row 2: Present program (left) + following program (right)
            HStack(spacing: 12) {
                if let cur = engine.metadata.presentProgram, !cur.title.isEmpty {
                    Text("\(cur.timeRangeString)  \(cur.title)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help("\(cur.timeRangeString) \(cur.title)")
                } else {
                    Text(engine.isReceiving ? "番組情報を取得中..." : "チャンネルを選択して視聴を開始できます")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if let next = engine.metadata.followingProgram, !next.title.isEmpty {
                    Text("次 \(next.timeRangeString) \(next.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 260, alignment: .trailing)
                        .help("次の番組: \(next.timeRangeString) \(next.title)")
                } else {
                    Text("次: --")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            // Row 3: Reserved single line for present program detail
            let detail = engine.metadata.presentProgram?.detail ?? ""
            Text(detail.isEmpty ? " " : detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(detail)
        }
        .frame(height: 58, alignment: .top)
    }

    private func tuneManual() {
        let trimmed = ui.manualChannelText.trimmingCharacters(in: .whitespaces)
        if let ch = Int(trimmed), (13...52).contains(ch) {
            audioEngine.reset()
            videoCanvas.render(nil)
            engine.tune(channel: ch)
        }
    }

    private func aribColor(_ index: Int) -> Color {
        switch index {
        case 0: return .white // avoid invisible black text on dark pill
        case 1: return Color(red: 1.0, green: 0.38, blue: 0.38) // red
        case 2: return Color(red: 0.40, green: 1.0, blue: 0.48) // green
        case 3: return Color(red: 1.0, green: 0.92, blue: 0.25) // yellow
        case 4: return Color(red: 0.45, green: 0.72, blue: 1.0)  // blue
        case 5: return Color(red: 1.0, green: 0.55, blue: 0.95) // magenta
        case 6: return Color(red: 0.38, green: 0.95, blue: 1.0)  // cyan
        default: return .white
        }
    }
}

private struct RecordingBadge: View {
    let state: RecordingState
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
            let elapsed = max(0, Int(ctx.date.timeIntervalSince(state.startTime ?? ctx.date)))
            let h = elapsed / 3600
            let m = (elapsed % 3600) / 60
            let s = elapsed % 60
            let mb = Double(state.bytesWritten) / 1_048_576.0
            let srtPart = state.subtitleCount > 0 ? " +字幕(\(state.subtitleCount))" : ""
            HStack(spacing: 6) {
                Circle()
                    .fill(.red)
                    .frame(width: 9, height: 9)
                Text(String(format: "REC %02d:%02d:%02d  %.1f MB (%@)%@", h, m, s, mb, state.format.rawValue.uppercased(), srtPart))
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.75), in: Capsule())
        }
    }
}

private struct HeadlessRecordingBanner: View {
    @ObservedObject var engine: ReceiverEngine

    var body: some View {
        VStack(spacing: 0) {
            ForEach(engine.headlessRecordings) { rec in
                TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
                    let elapsed = max(0, Int(ctx.date.timeIntervalSince(rec.startTime)))
                    let m = elapsed / 60
                    let s = elapsed % 60
                    let mb = Double(rec.bytesWritten) / 1_048_576.0
                    HStack(spacing: 10) {
                        Circle()
                            .fill(rec.isRecordingFile ? Color.red : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(rec.isRecordingFile ? "裏録画中" : "裏録画待機")
                            .font(.caption.bold())
                            .foregroundStyle(rec.isRecordingFile ? .red : .orange)
                        Text("ch\(rec.uhfChannel) \(rec.stationName)")
                            .font(.caption.weight(.semibold))
                        if !rec.programTitle.isEmpty {
                            Text(rec.programTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("SDR #\(rec.deviceIndex)")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.18), in: Capsule())
                        Text(String(format: "%02d:%02d · %.1f MB · SNR %.1f dB", m, s, mb, rec.snrDb))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if rec.subtitleCount > 0 {
                            Text("字幕 \(rec.subtitleCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button("停止") {
                            engine.stopHeadlessRecording(id: rec.id)
                        }
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.08))
                }
                Divider()
            }
            ForEach(engine.headlessRadioRecordings) { rec in
                TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
                    let elapsed = max(0, Int(ctx.date.timeIntervalSince(rec.startTime)))
                    let m = elapsed / 60
                    let s = elapsed % 60
                    let mb = Double(rec.bytesWritten) / 1_048_576.0
                    HStack(spacing: 10) {
                        Circle()
                            .fill(rec.isRecordingFile ? Color.red : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(rec.isRecordingFile ? "裏録音中" : "裏録音待機")
                            .font(.caption.bold())
                            .foregroundStyle(rec.isRecordingFile ? .red : .orange)
                        Text("\(rec.frequencyLabel) \(rec.stationName)")
                            .font(.caption.weight(.semibold))
                        if !rec.programTitle.isEmpty {
                            Text(rec.programTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("SDR #\(rec.deviceIndex)")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.18), in: Capsule())
                        Text(String(format: "%02d:%02d · %.1f MB · SNR %.1f dB", m, s, mb, rec.snrDb))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("停止") {
                            engine.stopHeadlessRadioRecording(id: rec.id)
                        }
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.08))
                }
                Divider()
            }
        }
    }
}

private struct SdrFourSlotStatusStrip: View {
    @ObservedObject var engine: ReceiverEngine
    @ObservedObject var dataEngine: DataDecoderEngine

    private struct SlotInfo {
        let dotColor: Color
        let label: String
        let tooltip: String
        let active: Bool
    }

    private func slotInfo(for idx: Int) -> SlotInfo {
        let dev = engine.devices.first { $0.index == idx }

        if let rec = engine.headlessRecordings.first(where: { $0.deviceIndex == idx }) {
            let station = rec.stationName.isEmpty ? "ch\(rec.uhfChannel)" : rec.stationName
            return SlotInfo(
                dotColor: .red,
                label: "#\(idx) 裏録",
                tooltip: "SDR #\(idx): 裏録画中 (UHF ch\(rec.uhfChannel) \(station))",
                active: true
            )
        }

        if let rec = engine.headlessRadioRecordings.first(where: { $0.deviceIndex == idx }) {
            let station = rec.stationName.isEmpty ? rec.frequencyLabel : rec.stationName
            return SlotInfo(
                dotColor: .red,
                label: "#\(idx) 裏録",
                tooltip: "SDR #\(idx): ラジオ裏録音中 (\(rec.frequencyLabel) \(station))",
                active: true
            )
        }

        if dataEngine.isRunning && dataEngine.activeDeviceIndex == idx {
            let short: String
            switch dataEngine.selectedMode {
            case .cw: short = dataEngine.cwRxMode.displayName
            case .meteor: short = "METEOR"
            default: short = dataEngine.selectedMode.shortName
            }
            let dot: Color = dataEngine.isAudioRecording ? .red : (dataEngine.selectedMode.isOther ? .purple : (dataEngine.selectedMode.isAmateur ? .orange : .cyan))
            let stateText = dataEngine.isAudioRecording ? "録音中" : "受信中"
            let labelSuffix = dev?.displayLabel ?? "SDR #\(idx)"
            return SlotInfo(
                dotColor: dot,
                label: "#\(idx) \(short)",
                tooltip: "\(labelSuffix) (\(dataEngine.selectedMode.displayName) \(stateText))",
                active: true
            )
        }

        if engine.isReceiving && engine.activeDeviceIndex == idx {
            let rec = engine.recordingState.isRecording
            let labelSuffix = dev?.displayLabel ?? "SDR #\(idx)"
            return SlotInfo(
                dotColor: rec ? .red : .green,
                label: "#\(idx) TV",
                tooltip: "\(labelSuffix) (TV \(rec ? "録画中" : "受信中"))",
                active: true
            )
        }

        if engine.radioIsPlaying && engine.activeDeviceIndex == idx {
            let rec = engine.radioIsRecording
            let labelSuffix = dev?.displayLabel ?? "SDR #\(idx)"
            return SlotInfo(
                dotColor: rec ? .red : .green,
                label: "#\(idx) ラジオ",
                tooltip: "\(labelSuffix) (ラジオ \(rec ? "録音中" : "受信中"))",
                active: true
            )
        }

        if let dev {
            return SlotInfo(
                dotColor: dev.isBlogV4 ? .teal : .blue.opacity(0.85),
                label: "#\(idx) \(dev.isBlogV4 ? "V4" : "待機")",
                tooltip: "\(dev.displayLabel) (待機中)",
                active: false
            )
        }

        return SlotInfo(
            dotColor: .secondary.opacity(0.35),
            label: "#\(idx) --",
            tooltip: "SDR #\(idx): 未接続",
            active: false
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<4, id: \.self) { idx in
                let info = slotInfo(for: idx)
                HStack(spacing: 4) {
                    Circle()
                        .fill(info.dotColor)
                        .frame(width: 6, height: 6)
                    Text(info.label)
                        .font(.system(size: 10, weight: info.active ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(info.active ? .primary : .secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(minWidth: 56, alignment: .leading)
                .background(
                    info.active ? info.dotColor.opacity(0.14) : Color.secondary.opacity(0.08),
                    in: Capsule()
                )
                .help(info.tooltip)
            }

            Button {
                engine.refreshDevices()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("SDR デバイス一覧を再スキャン")
        }
    }
}
