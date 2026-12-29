import SDRMasterCore
import SwiftUI

private final class RadioScanUIState: ObservableObject {
    @Published var band: RadioBand = .fm
    @Published var startText: String = "76.0"
    @Published var endText: String = "95.0"
    @Published var stepHz: UInt32 = 100_000
    @Published var snrThreshold: Double = 8.0

    func applyDefaults(for b: RadioBand) {
        band = b
        switch b {
        case .fm:
            startText = "76.0"
            endText = "95.0"
            stepHz = 100_000
            snrThreshold = 8.0
        case .am:
            startText = "531"
            endText = "1629"
            stepHz = 9_000
            snrThreshold = 6.0
        case .sw:
            startText = "3.900"
            endText = "9.900"
            stepHz = 5_000
            snrThreshold = 6.0
        }
    }

    func parseFreqHz(_ text: String) -> UInt32? {
        guard let v = Double(text.trimmingCharacters(in: .whitespaces)), v > 0 else { return nil }
        return (band == .am) ? UInt32(v * 1000.0) : UInt32(v * 1_000_000.0)
    }
}

struct RadioScanSheet: View {
    @ObservedObject var engine: ReceiverEngine
    let audioEngine: AudioOutputEngine
    @Environment(\.dismiss) private var dismiss

    @StateObject private var ui = RadioScanUIState()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("ラジオ チャンネル自動スキャン", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.title3.bold())
                Spacer()
                Button("閉じる") {
                    if engine.radioScanProgress.isScanning {
                        engine.cancelRadioScan()
                    }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 12) {
                Picker("バンド", selection: Binding(
                    get: { ui.band },
                    set: { ui.applyDefaults(for: $0) }
                )) {
                    ForEach(RadioBand.allCases) { b in
                        Text(b.displayName).tag(b)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
                .disabled(engine.radioScanProgress.isScanning)

                Spacer()

                if engine.radioScanProgress.isScanning {
                    Button(role: .destructive) {
                        engine.cancelRadioScan()
                    } label: {
                        Label("中止", systemImage: "stop.fill")
                    }
                } else {
                    Button {
                        guard let start = ui.parseFreqHz(ui.startText),
                              let end = ui.parseFreqHz(ui.endText) else { return }
                        audioEngine.stop()
                        engine.startRadioScan(
                            band: ui.band,
                            startHz: min(start, end),
                            endHz: max(start, end),
                            stepHz: ui.stepHz,
                            snrThresholdDb: Float(ui.snrThreshold)
                        )
                    } label: {
                        Label("スキャン開始", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            HStack(spacing: 10) {
                Text("範囲:")
                    .font(.caption)
                TextField("", text: $ui.startText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 74)
                    .disabled(engine.radioScanProgress.isScanning)
                Text("〜")
                TextField("", text: $ui.endText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 74)
                    .disabled(engine.radioScanProgress.isScanning)
                Text(ui.band == .am ? "kHz" : "MHz")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Text(String(format: "SNR しきい値 %.0f dB", ui.snrThreshold))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Slider(value: $ui.snrThreshold, in: 3...20, step: 1)
                    .frame(width: 110)
                    .disabled(engine.radioScanProgress.isScanning)
            }

            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: engine.radioScanProgress.isScanning ? engine.radioScanProgress.fraction : (engine.radioScanProgress.foundStations.isEmpty ? 0 : 1))
                Text(engine.radioScanProgress.statusText.isEmpty ? "「スキャン開始」を押して受信可能な放送局を検索します。" : engine.radioScanProgress.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Text("検出された放送局 (\(engine.radioScanProgress.foundStations.count))")
                    .font(.headline)
                Spacer()
                Button("すべてプリセット登録") {
                    engine.addScannedRadioPresets(engine.radioScanProgress.foundStations)
                }
                .controlSize(.small)
                .disabled(engine.radioScanProgress.foundStations.isEmpty)
            }

            if engine.radioScanProgress.foundStations.isEmpty {
                ContentUnavailableView(
                    engine.radioScanProgress.isScanning ? "探索中..." : "放送局はまだ見つかっていません",
                    systemImage: "radio",
                    description: Text("しきい値を少し下げるか、アンテナ・ゲイン設定を確認してお試しください。")
                )
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                List(engine.radioScanProgress.foundStations) { hit in
                    HStack(spacing: 10) {
                        Text(hit.frequencyLabel)
                            .font(.callout.monospacedDigit().bold())
                            .frame(width: 90, alignment: .leading)
                        Text(hit.stationName)
                            .font(.callout)
                            .lineLimit(1)
                        if hit.stereoLocked {
                            Text("STEREO")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.green, in: Capsule())
                        }
                        Spacer()
                        Text(String(format: "%.1f dB", hit.snrDb))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("聴く") {
                            engine.cancelRadioScan()
                            audioEngine.reset()
                            engine.tuneRadio(freqHz: hit.freqHz, mode: hit.mode, band: hit.band, stationName: hit.stationName)
                            dismiss()
                        }
                        .controlSize(.small)
                        Button("登録") {
                            engine.addScannedRadioPresets([hit])
                        }
                        .controlSize(.small)
                    }
                }
                .frame(minHeight: 180)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
        .onAppear {
            ui.applyDefaults(for: engine.radioBand)
        }
    }
}
