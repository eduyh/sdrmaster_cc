import SDRMasterCore
import SwiftUI

private final class ScanSheetState: ObservableObject {
    @Published var startCh: Int = 13
    @Published var endCh: Int = 52
}

struct ChannelScanSheet: View {
    @ObservedObject var engine: ReceiverEngine
    @Environment(\.dismiss) private var dismiss

    @StateObject private var ui = ScanSheetState()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("UHF チャンネル自動スキャン", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.title3.bold())
                Spacer()
                Button("閉じる") {
                    if engine.scanProgress.isScanning {
                        engine.cancelScan()
                    }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 12) {
                Text("スキャン範囲:")
                Picker("開始", selection: $ui.startCh) {
                    ForEach(13...52, id: \.self) { ch in
                        Text("\(ch)ch").tag(ch)
                    }
                }
                .labelsHidden()
                .frame(width: 85)
                .disabled(engine.scanProgress.isScanning)

                Text("〜")

                Picker("終了", selection: $ui.endCh) {
                    ForEach(ui.startCh...52, id: \.self) { ch in
                        Text("\(ch)ch").tag(ch)
                    }
                }
                .labelsHidden()
                .frame(width: 85)
                .disabled(engine.scanProgress.isScanning)

                Spacer()

                if engine.scanProgress.isScanning {
                    Button(role: .destructive) {
                        engine.cancelScan()
                    } label: {
                        Label("中止", systemImage: "stop.fill")
                    }
                } else {
                    Button {
                        engine.startScan(startCh: ui.startCh, endCh: max(ui.startCh, ui.endCh))
                    } label: {
                        Label("スキャン開始", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: engine.scanProgress.isScanning ? engine.scanProgress.fraction : (engine.scanProgress.foundChannels.isEmpty ? 0 : 1))
                HStack {
                    Text(engine.scanProgress.statusText.isEmpty ? "「スキャン開始」を押して受信可能な放送局を検索します。" : engine.scanProgress.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if engine.scanProgress.isScanning {
                        Text(String(format: "RF %.1f dBFS", engine.telemetry.signalLevelDbfs))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            Text("検出された放送局 (\(engine.scanProgress.foundChannels.count))")
                .font(.headline)

            if engine.scanProgress.foundChannels.isEmpty {
                ContentUnavailableView(
                    engine.scanProgress.isScanning ? "探索中..." : "放送局はまだ見つかっていません",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("アンテナの向きや Settings のゲイン設定を調整してお試しください。")
                )
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                List(engine.scanProgress.foundChannels) { ch in
                    HStack {
                        Text("ch\(ch.uhfChannel)")
                            .font(.body.monospacedDigit().bold())
                            .frame(width: 52, alignment: .leading)
                        VStack(alignment: .leading) {
                            Text(ch.displayName)
                                .font(.body.weight(.medium))
                            if !ch.lastProgramTitle.isEmpty {
                                Text(ch.lastProgramTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(String(format: "%.1f dB", ch.signalSnrDb))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 180)
            }
        }
        .padding(20)
        .frame(width: 520, height: 460)
    }
}
