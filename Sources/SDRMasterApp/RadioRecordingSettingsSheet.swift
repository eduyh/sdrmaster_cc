import AppKit
import SDRMasterCore
import SwiftUI

private final class RadioRecordingSettingsUIState: ObservableObject {
    @Published var format: RadioAudioFormat = .m4a
    @Published var directoryPath: String = ""
    @Published var autoStopMinutes: Int = 0

    // Manual reservation form
    @Published var selectedPresetId: String = ""
    @Published var startTime: Date = Date().addingTimeInterval(300)
    @Published var durationMinutes: Int = 30
    @Published var title: String = ""
    @Published var resFormat: RadioAudioFormat = .m4a
    @Published var isHeadless: Bool = true
}

struct RadioRecordingSettingsSheet: View {
    @ObservedObject var engine: ReceiverEngine
    @Environment(\.dismiss) private var dismiss

    @StateObject private var ui = RadioRecordingSettingsUIState()

    private let autoStopOptions: [Int] = [0, 15, 30, 60, 90, 120]

    private var currentFreqLabel: String {
        engine.radioBand == .am
            ? "\(engine.radioFrequencyHz / 1000) kHz"
            : String(format: "%.3f MHz", Double(engine.radioFrequencyHz) / 1_000_000.0)
    }

    private var stopTimeLabel: String? {
        guard engine.radioIsRecording, let stopAt = engine.radioRecordStopAt else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm:ss"
        return df.string(from: stopAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("ラジオ録音設定・予約管理", systemImage: "clock.badge.checkmark")
                    .font(.title3.bold())
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            // Basic recording settings (compact)
            GroupBox("録音基本設定") {
                VStack(spacing: 8) {
                    HStack(spacing: 16) {
                        Picker("保存形式", selection: $ui.format) {
                            ForEach(RadioAudioFormat.allCases) { fmt in
                                Text(fmt.displayName).tag(fmt)
                            }
                        }
                        .frame(maxWidth: 260)

                        Picker("自動停止", selection: $ui.autoStopMinutes) {
                            ForEach(autoStopOptions, id: \.self) { min in
                                Text(min == 0 ? "OFF（手動停止）" : "\(min) 分後").tag(min)
                            }
                        }
                        .frame(maxWidth: 220)

                        Spacer()
                    }

                    HStack(spacing: 8) {
                        Text("保存先:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(ui.directoryPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("選択...") { pickFolder() }
                            .controlSize(.small)
                        Button("標準") {
                            ui.directoryPath = AppStoragePaths.defaultRecordingsDirectory.path
                        }
                        .controlSize(.small)
                        Button("開く") {
                            let url = URL(fileURLWithPath: ui.directoryPath, isDirectory: true)
                            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(url)
                        }
                        .controlSize(.small)
                    }

                    if let stopLabel = stopTimeLabel {
                        HStack(spacing: 6) {
                            Image(systemName: "clock.badge.fill")
                                .foregroundStyle(.orange)
                            Text("現在の録音は \(stopLabel) に自動停止します")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                }
                .padding(6)
            }

            // Manual reservation form (matching TV ReservationSheetView)
            GroupBox("手動で予約を追加") {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Picker("局 / 周波数", selection: $ui.selectedPresetId) {
                            Text("現在の周波数 (\(currentFreqLabel))").tag("")
                            ForEach(engine.radioPresets) { preset in
                                Text("\(preset.name) (\(preset.frequencyLabel))")
                                    .tag(preset.id.uuidString)
                            }
                        }
                        .frame(maxWidth: 280)

                        DatePicker("開始", selection: $ui.startTime, displayedComponents: [.date, .hourAndMinute])

                        Stepper(value: $ui.durationMinutes, in: 1...360, step: 5) {
                            Text("\(ui.durationMinutes) 分")
                                .monospacedDigit()
                        }
                        .frame(width: 110)
                    }

                    HStack(spacing: 10) {
                        TextField("番組名（任意）", text: $ui.title)
                            .textFieldStyle(.roundedBorder)

                        Picker("形式", selection: $ui.resFormat) {
                            ForEach(RadioAudioFormat.allCases) { f in
                                Text(f.rawValue.uppercased()).tag(f)
                            }
                        }
                        .frame(width: 110)

                        Toggle("聴取せず録音", isOn: $ui.isHeadless)
                            .toggleStyle(.checkbox)
                            .font(.caption)

                        Button {
                            addManualReservation()
                        } label: {
                            Label("予約追加", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(6)
            }

            // Reservations list
            if engine.radioReservations.isEmpty {
                ContentUnavailableView(
                    "予約はありません",
                    systemImage: "calendar",
                    description: Text("ラジオ番組表の「録音予約」または上のフォームから追加できます。")
                )
                .frame(maxWidth: .infinity, minHeight: 190)
            } else {
                List(engine.radioReservations) { r in
                    HStack(spacing: 12) {
                        statusBadge(r.status)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.timeRangeString)  \(r.frequencyLabel)  \(r.stationName)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(r.programTitle)
                                .font(.callout.weight(.medium))
                            if let err = r.errorMessage, !err.isEmpty {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                        Spacer()
                        if r.isHeadless {
                            Text("裏録音")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.15), in: Capsule())
                        }
                        Text(r.format.rawValue.uppercased())
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: Capsule())

                        if let path = r.savedFilePath {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.borderless)
                            .help("Finder で表示")
                        }

                        Button(role: .destructive) {
                            engine.removeRadioReservation(id: r.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 190)
            }

            HStack {
                Image(systemName: "moon.zzz")
                    .foregroundStyle(.secondary)
                Text("予約の 2 分前〜録音中は Mac の自動スリープを自動的に抑止します（保存先はワンセグ録画・データ受信と共通）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(18)
        .frame(width: 740, height: 600)
        .onAppear {
            ui.format = engine.settings.radioRecordingFormat
            ui.resFormat = engine.settings.radioRecordingFormat
            ui.directoryPath = engine.settings.recordingDirectoryPath
            ui.autoStopMinutes = engine.radioRecordAutoStopMinutes
            ui.isHeadless = engine.settings.headlessReservationDefault
            if let curPreset = engine.radioPresets.first(where: { $0.freqHz == engine.radioFrequencyHz && $0.band == engine.radioBand }) {
                ui.selectedPresetId = curPreset.id.uuidString
            } else {
                ui.selectedPresetId = ""
            }
        }
        .onChange(of: ui.format) { _, newFormat in
            var s = engine.settings
            if s.radioRecordingFormat != newFormat {
                s.radioRecordingFormat = newFormat
                engine.applySettings(s)
            }
        }
        .onChange(of: ui.directoryPath) { _, newPath in
            guard !newPath.isEmpty else { return }
            var s = engine.settings
            if s.recordingDirectoryPath != newPath {
                s.recordingDirectoryPath = newPath
                engine.applySettings(s)
            }
        }
        .onChange(of: ui.autoStopMinutes) { _, newMinutes in
            if engine.radioRecordAutoStopMinutes != newMinutes {
                engine.updateRadioAutoStopMinutes(newMinutes)
            }
        }
    }

    private func addManualReservation() {
        let freqHz: UInt32
        let band: RadioBand
        let mode: RadioMode
        let stationName: String

        if !ui.selectedPresetId.isEmpty,
           let preset = engine.radioPresets.first(where: { $0.id.uuidString == ui.selectedPresetId }) {
            freqHz = preset.freqHz
            band = preset.band
            mode = preset.mode
            stationName = preset.name
        } else {
            freqHz = engine.radioFrequencyHz
            band = engine.radioBand
            mode = engine.radioMode
            stationName = engine.radioCurrentStationName.isEmpty ? currentFreqLabel : engine.radioCurrentStationName
        }

        let cleanTitle = ui.title.trimmingCharacters(in: .whitespaces)
        engine.addRadioReservation(
            freqHz: freqHz,
            band: band,
            mode: mode,
            stationName: stationName,
            programTitle: cleanTitle.isEmpty ? "タイマー録音" : cleanTitle,
            startTime: ui.startTime,
            endTime: ui.startTime.addingTimeInterval(TimeInterval(ui.durationMinutes * 60)),
            format: ui.resFormat,
            isHeadless: ui.isHeadless
        )
        ui.title = ""
    }

    private func statusBadge(_ status: ReservationStatus) -> some View {
        let color: Color
        let label: String
        switch status {
        case .scheduled:
            color = .blue
            label = "予約中"
        case .preTuning:
            color = .orange
            label = "待機選局中"
        case .recording:
            color = .red
            label = "録音中"
        case .completed:
            color = .green
            label = "完了"
        case .failed:
            color = .gray
            label = "失敗"
        case .cancelled:
            color = .secondary
            label = "中止"
        }
        return Text(label)
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color, in: Capsule())
            .frame(width: 78)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: ui.directoryPath, isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            ui.directoryPath = url.path
        }
    }
}
