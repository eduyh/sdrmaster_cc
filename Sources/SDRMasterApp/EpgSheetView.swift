import SDRMasterCore
import SwiftUI

private final class EpgSheetUIState: ObservableObject {
    @Published var selectedChannel: Int? = nil
}

struct EpgSheetView: View {
    @ObservedObject var engine: ReceiverEngine
    let audioEngine: AudioOutputEngine
    let videoCanvas: VideoCanvasNSView
    @Environment(\.dismiss) private var dismiss

    @StateObject private var ui = EpgSheetUIState()

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Label("ワンセグ 番組表 (EPG)", systemImage: "list.bullet.rectangle.portrait")
                    .font(.title3.bold())

                Spacer()

                if engine.epgRefreshProgress.isRefreshing {
                    HStack(spacing: 8) {
                        ProgressView(value: engine.epgRefreshProgress.fraction)
                            .frame(width: 110)
                        Text(engine.epgRefreshProgress.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("中止", role: .destructive) {
                            engine.cancelEpgRefresh()
                        }
                        .controlSize(.small)
                    }
                } else {
                    Button {
                        engine.refreshAllEpg()
                    } label: {
                        Label("全局 EPG 更新", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.channels.isEmpty || engine.recordingState.isRecording)
                }

                Button("閉じる") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            HStack(spacing: 0) {
                // Channel column
                List(engine.channels, selection: $ui.selectedChannel) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("ch\(entry.uhfChannel)")
                                .font(.caption.monospacedDigit().bold())
                            Spacer()
                            let cnt = engine.epgByChannel[entry.uhfChannel]?.count ?? 0
                            if cnt > 0 {
                                Text("\(cnt)番組")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(entry.displayName)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                    }
                    .tag(entry.uhfChannel)
                }
                .frame(width: 200)

                Divider()

                // Programs list
                if let ch = ui.selectedChannel ?? engine.currentChannel ?? engine.channels.first?.uhfChannel {
                    let station = engine.channels.first(where: { $0.uhfChannel == ch })?.displayName ?? "UHF \(ch)ch"
                    let programs = (engine.epgByChannel[ch] ?? []).sorted {
                        ($0.startTime ?? .distantFuture) < ($1.startTime ?? .distantFuture)
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("\(station) (ch\(ch))")
                                .font(.headline)
                            Spacer()
                            Button {
                                engine.startHeadlessRecording(
                                    channel: ch,
                                    stationName: station
                                )
                                dismiss()
                            } label: {
                                Label("視聴せず録画", systemImage: "record.circle")
                            }
                            .controlSize(.small)

                            Button {
                                audioEngine.reset()
                                videoCanvas.render(nil)
                                engine.tune(channel: ch)
                                dismiss()
                            } label: {
                                Label("この局を選局", systemImage: "play.fill")
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        Divider()

                        if programs.isEmpty {
                            ContentUnavailableView(
                                "番組情報がありません",
                                systemImage: "calendar.badge.exclamationmark",
                                description: Text("「全局 EPG 更新」を押すか、このチャンネルを数秒視聴するとワンセグ L-EIT から自動取得されます。")
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List(Array(programs.enumerated()), id: \.offset) { _, prog in
                                EpgProgramRow(
                                    program: prog,
                                    channel: ch,
                                    stationName: station,
                                    isReserved: engine.isProgramReserved(channel: ch, program: prog),
                                    onTune: {
                                        audioEngine.reset()
                                        videoCanvas.render(nil)
                                        engine.tune(channel: ch)
                                        dismiss()
                                    },
                                    onHeadlessRecord: {
                                        engine.startHeadlessRecording(
                                            channel: ch,
                                            stationName: station,
                                            programTitle: prog.title
                                        )
                                        dismiss()
                                    },
                                    onToggleReserve: {
                                        engine.toggleReservation(channel: ch, stationName: station, program: prog)
                                    }
                                )
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "チャンネル未登録",
                        systemImage: "tv",
                        description: Text("先にチャンネルスキャンを実行してください。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Divider()

            HStack {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("ワンセグ L-EIT（PID 0x0027）仕様により、各局あたり直近の数番組〜最大約 10 番組まで取得できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 780, height: 540)
        .onAppear {
            ui.selectedChannel = engine.currentChannel ?? engine.channels.first?.uhfChannel
        }
    }
}

private struct EpgProgramRow: View {
    let program: ProgramInfo
    let channel: Int
    let stationName: String
    let isReserved: Bool
    let onTune: () -> Void
    let onHeadlessRecord: () -> Void
    let onToggleReserve: () -> Void

    private var isNowOnAir: Bool {
        guard let start = program.startTime else { return false }
        let end = start.addingTimeInterval(TimeInterval(max(60, program.durationSeconds)))
        let now = Date()
        return now >= start && now < end
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isNowOnAir {
                        Text("放送中")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.red, in: Capsule())
                    }
                    Text(program.timeRangeString)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                    if isReserved {
                        Label("予約済", systemImage: "record.circle.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.red)
                    }
                }
                Text(program.title)
                    .font(.callout.weight(.semibold))
                if !program.detail.isEmpty {
                    Text(program.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }

            Spacer()

            VStack(spacing: 6) {
                if isNowOnAir {
                    Button("視聴") { onTune() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Button("視聴せず録画") { onHeadlessRecord() }
                        .controlSize(.small)
                }
                Button {
                    onToggleReserve()
                } label: {
                    Text(isReserved ? "予約解除" : "録画予約")
                }
                .controlSize(.small)
                .tint(isReserved ? .red : .accentColor)
                .disabled(program.startTime == nil)
            }
        }
        .padding(.vertical, 4)
    }
}
