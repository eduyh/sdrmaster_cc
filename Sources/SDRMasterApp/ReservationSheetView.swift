import AppKit
import SDRMasterCore
import SwiftUI

private final class ReservationUIState: ObservableObject {
    @Published var selectedChannel: Int = 14
    @Published var startTime: Date = Date().addingTimeInterval(300)
    @Published var durationMinutes: Int = 30
    @Published var title: String = ""
    @Published var format: RecordingFormat = .mp4
    @Published var isHeadless: Bool = true
}

struct ReservationSheetView: View {
    @ObservedObject var engine: ReceiverEngine
    @Environment(\.dismiss) private var dismiss

    @StateObject private var ui = ReservationUIState()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("録画予約管理", systemImage: "clock.badge.checkmark")
                    .font(.title3.bold())
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            // Manual reservation form
            GroupBox("手動で予約を追加") {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Picker("チャンネル", selection: $ui.selectedChannel) {
                            if engine.channels.isEmpty {
                                ForEach(13...52, id: \.self) { ch in
                                    Text("UHF \(ch)ch").tag(ch)
                                }
                            } else {
                                ForEach(engine.channels) { c in
                                    Text("ch\(c.uhfChannel) \(c.displayName)").tag(c.uhfChannel)
                                }
                            }
                        }
                        .frame(maxWidth: 220)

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

                        Picker("形式", selection: $ui.format) {
                            ForEach(RecordingFormat.allCases) { f in
                                Text(f.rawValue.uppercased()).tag(f)
                            }
                        }
                        .frame(width: 110)

                        Toggle("視聴せず録画", isOn: $ui.isHeadless)
                            .toggleStyle(.checkbox)
                            .font(.caption)

                        Button {
                            let stName = engine.channels.first(where: { $0.uhfChannel == ui.selectedChannel })?.displayName ?? "UHF \(ui.selectedChannel)ch"
                            let title = ui.title.trimmingCharacters(in: .whitespaces).isEmpty ? "タイマー録画" : ui.title
                            engine.addReservation(
                                channel: ui.selectedChannel,
                                stationName: stName,
                                programTitle: title,
                                startTime: ui.startTime,
                                endTime: ui.startTime.addingTimeInterval(TimeInterval(ui.durationMinutes * 60)),
                                format: ui.format,
                                isHeadless: ui.isHeadless
                            )
                            ui.title = ""
                        } label: {
                            Label("予約追加", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(6)
            }

            // Reservations list
            if engine.reservations.isEmpty {
                ContentUnavailableView(
                    "予約はありません",
                    systemImage: "calendar",
                    description: Text("番組表 (EPG) の「録画予約」または上のフォームから追加できます。")
                )
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(engine.reservations) { r in
                    HStack(spacing: 12) {
                        statusBadge(r.status)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.timeRangeString)  ch\(r.uhfChannel) \(r.stationName)")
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
                            Text("裏録画")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.15), in: Capsule())
                        }
                        if r.subtitleFilePath != nil {
                            Text(".SRT")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.15), in: Capsule())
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
                            engine.removeReservation(id: r.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 220)
            }

            HStack {
                Image(systemName: "moon.zzz")
                    .foregroundStyle(.secondary)
                Text("予約の 2 分前〜録画中は Mac の自動スリープを自動的に抑止します（アプリを起動したままにしてください）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(18)
        .frame(width: 720, height: 500)
        .onAppear {
            ui.selectedChannel = engine.currentChannel ?? engine.channels.first?.uhfChannel ?? 14
            ui.format = engine.settings.recordingFormat
            ui.isHeadless = engine.settings.headlessReservationDefault
        }
    }

    private func statusBadge(_ status: ReservationStatus) -> some View {
        let color: Color
        switch status {
        case .scheduled: color = .blue
        case .preTuning: color = .orange
        case .recording: color = .red
        case .completed: color = .green
        case .failed: color = .gray
        case .cancelled: color = .secondary
        }
        return Text(status.displayLabel)
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color, in: Capsule())
            .frame(width: 78)
    }
}
