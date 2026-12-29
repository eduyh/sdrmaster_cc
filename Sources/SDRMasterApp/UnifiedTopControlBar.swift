import AppKit
import SwiftUI

struct UnifiedTopControlBar: View {
    let title: String
    let subtitle: String
    let isReceiving: Bool
    let onToggleReceive: () -> Void
    let recordTitle: String
    let isRecording: Bool
    let recordDisabled: Bool
    let recordHelp: String
    let onToggleRecord: () -> Void
    let revealPath: String?
    let activeDeviceIndex: Int?
    let activeDeviceIsBlogV4: Bool
    let activeDeviceTooltip: String
    let signalDbfs: Float
    let snrDb: Float
    let audioSupported: Bool
    let isAudioActive: Bool
    @Binding var volume: Double
    let muteHelp: String
    let onToggleMute: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // 1. Current mode & status (fixed width to prevent layout jitter)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 155, alignment: .leading)

            // 2. Receive start / stop button
            if isReceiving {
                Button(action: onToggleReceive) {
                    Label("停止", systemImage: "stop.fill")
                        .frame(minWidth: 68)
                }
                .tint(.red)
            } else {
                Button(action: onToggleReceive) {
                    Label("受信開始", systemImage: "play.fill")
                        .frame(minWidth: 68)
                }
                .buttonStyle(.borderedProminent)
            }

            // 3. Record / Stop button (+ optional reveal / clear icons)
            Button(action: onToggleRecord) {
                Label(
                    recordTitle,
                    systemImage: isRecording ? "record.circle.fill" : "record.circle"
                )
                .monospacedDigit()
                .lineLimit(1)
            }
            .controlSize(.small)
            .tint(isRecording ? .red : .accentColor)
            .disabled(recordDisabled)
            .keyboardShortcut("r", modifiers: .command)
            .help(recordHelp)

            if let path = revealPath {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("最後の保存ファイルを Finder で表示")
            }

            Spacer(minLength: 8)

            // 4. SDR device number badge (always fixed width)
            Group {
                if let devIdx = activeDeviceIndex {
                    Text("SDR #\(devIdx)" + (activeDeviceIsBlogV4 ? " V4" : ""))
                        .foregroundStyle(.primary)
                        .frame(width: 64, alignment: .center)
                        .padding(.vertical, 3)
                        .background(
                            activeDeviceIsBlogV4 ? Color.green.opacity(0.2) : Color.secondary.opacity(0.16),
                            in: Capsule()
                        )
                } else {
                    Text("SDR --")
                        .foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .center)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.10), in: Capsule())
                }
            }
            .font(.caption2.monospacedDigit().bold())
            .lineLimit(1)
            .help(activeDeviceTooltip)

            // 5. RF / SNR telemetry (fixed width)
            Text(String(format: "RF %+5.1f dBFS  SNR %4.1f dB", signalDbfs, snrDb))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 178, alignment: .trailing)

            // 6. Volume slider & mute toggle
            HStack(spacing: 6) {
                Slider(value: $volume, in: 0...1)
                    .frame(width: 76)
                    .disabled(!audioSupported)

                Button(action: onToggleMute) {
                    Image(systemName: (audioSupported && isAudioActive && volume > 0) ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .frame(width: 20)
                }
                .buttonStyle(.borderless)
                .disabled(!audioSupported)
                .keyboardShortcut("m", modifiers: .command)
                .help(muteHelp)
            }
            .opacity(audioSupported ? 1.0 : 0.45)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
