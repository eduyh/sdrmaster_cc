import AppKit
import SDRMasterCore
import SwiftUI

struct TopBarRfControl {
    let deviceKey: String
    let deviceLabel: String
    let refFreqHz: UInt32
    let isRunning: Bool
    let effectiveGainTenthDb: Int?
    let profile: DeviceRfProfile
    let onUpdateProfile: (DeviceRfProfile) -> Void
}

private final class TopBarPopoverState: ObservableObject {
    @Published var showRfPopover: Bool = false
}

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
    var rfControl: TopBarRfControl? = nil

    @StateObject private var popState = TopBarPopoverState()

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

            // 4b. Unified per-dongle RF Gain / PPM popover trigger
            if let rf = rfControl {
                let gainText = rf.profile.autoGain
                    ? "AGC"
                    : String(format: "%.0fdB", Double(rf.effectiveGainTenthDb ?? rf.profile.manualGainTenthDb) / 10.0)
                let ppmText = rf.profile.ppmCorrection == 0
                    ? "0ppm"
                    : String(format: "%+dppm", rf.profile.ppmCorrection)
                Button {
                    popState.showRfPopover.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "slider.horizontal.3")
                        Text("\(gainText)·\(ppmText)")
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("ドングル別の RF ゲイン / PPM 補正を調整")
                .popover(isPresented: $popState.showRfPopover, arrowEdge: .bottom) {
                    rfPopoverContent(rf)
                }
            }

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

    @ViewBuilder
    private func rfPopoverContent(_ rf: TopBarRfControl) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(Color.accentColor)
                Text(rf.deviceLabel.isEmpty ? "既定ドングル" : rf.deviceLabel)
                    .font(.caption.bold())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("ドングル別保存")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }

            Divider()

            // RF Gain
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Toggle("RF AGC（自動ゲイン）", isOn: Binding(
                        get: { rf.profile.autoGain },
                        set: { autoOn in
                            var p = rf.profile
                            p.autoGain = autoOn
                            rf.onUpdateProfile(p)
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    Spacer()
                    if rf.profile.autoGain && rf.isRunning {
                        Text("AGC動作中")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                    } else if !rf.profile.autoGain, rf.isRunning, let eff = rf.effectiveGainTenthDb {
                        Text(String(format: "実効 %.1f dB", Double(eff) / 10.0))
                            .font(.caption2.monospacedDigit().bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }

                if !rf.profile.autoGain {
                    HStack(spacing: 8) {
                        Text("ゲイン")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { Double(rf.profile.manualGainTenthDb) / 10.0 },
                                set: { db in
                                    var p = rf.profile
                                    p.manualGainTenthDb = Int((db * 10.0).rounded())
                                    rf.onUpdateProfile(p)
                                }
                            ),
                            in: 0.0...49.6,
                            step: 1.0
                        )
                        Text(String(format: "%.1f dB", Double(rf.profile.manualGainTenthDb) / 10.0))
                            .font(.caption.monospacedDigit())
                            .frame(width: 54, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        Text("プリセット:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach([200, 320, 400, 450], id: \.self) { tenth in
                            Button("\(tenth / 10) dB") {
                                var p = rf.profile
                                p.manualGainTenthDb = tenth
                                rf.onUpdateProfile(p)
                            }
                            .controlSize(.mini)
                        }
                    }
                }
            }

            Divider()

            // PPM Correction
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("PPM 周波数補正")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(rf.profile.ppmCorrection) ppm")
                        .font(.caption.monospacedDigit().bold())
                }
                HStack(spacing: 4) {
                    ForEach([-10, -1, 1, 10], id: \.self) { step in
                        Button(step > 0 ? "+\(step)" : "\(step)") {
                            var p = rf.profile
                            p.ppmCorrection = max(-150, min(150, p.ppmCorrection + step))
                            rf.onUpdateProfile(p)
                        }
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                    }
                    Button("0") {
                        var p = rf.profile
                        p.ppmCorrection = 0
                        rf.onUpdateProfile(p)
                    }
                    .controlSize(.small)
                    .disabled(rf.profile.ppmCorrection == 0)
                }
                let refMhz = Double(rf.refFreqHz) / 1_000_000.0
                let khzPer10Ppm = Double(rf.refFreqHz) * 10e-6 / 1000.0
                Text(String(format: "現在周波数 (%.3f MHz) で 10 ppm ≈ %.1f kHz", refMhz, khzPer10Ppm))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Text("※ このドングル固有の設定として自動保存され、受信中も即座に反映されます（VDL2 / FT8 / WSPR / DCR 等に有効）。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 340)
    }
}
