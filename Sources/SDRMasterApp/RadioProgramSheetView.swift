import SDRMasterCore
import SwiftUI

private final class RadioProgramSheetState: ObservableObject {
    @Published var selectedStationId: String? = nil
    @Published var nowTick: Date = Date()
}

struct RadioProgramSheetView: View {
    @ObservedObject var engine: ReceiverEngine
    let audioEngine: AudioOutputEngine
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ui = RadioProgramSheetState()

    private var sortedGuides: [RadioStationGuide] {
        engine.radioGuidesByStationId.values.sorted {
            $0.stationName.localizedCompare($1.stationName) == .orderedAscending
        }
    }

    private var selectedGuide: RadioStationGuide? {
        if let sid = ui.selectedStationId, let g = engine.radioGuidesByStationId[sid] {
            return g
        }
        return sortedGuides.first
    }

    private func matchingPreset(for stationId: String) -> RadioStationPreset? {
        engine.radioPresets.first { $0.radikoStationId == stationId }
    }

    private var lastUpdatedLabel: String {
        guard let date = engine.radioXmlLastUpdated else { return "未取得" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "Asia/Tokyo")
        df.dateFormat = "HH:mm:ss"
        return df.string(from: date)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ラジオ番組表 (radiko XML)")
                        .font(.headline)
                    HStack(spacing: 8) {
                        if !engine.radioResolvedAreaId.isEmpty {
                            Text("エリア: \(RadikoArea.displayName(for: engine.radioResolvedAreaId)) (\(engine.radioResolvedAreaId))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("最終更新: \(lastUpdatedLabel)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if engine.radioXmlLoading {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    engine.refreshRadioProgramXml(force: true)
                } label: {
                    Label("更新", systemImage: "arrow.clockwise")
                }
                .disabled(engine.radioXmlLoading || !engine.settings.radioProgramXmlEnabled)

                Button("閉じる") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            if let err = engine.radioXmlError, engine.radioGuidesByStationId.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("再試行") {
                        engine.refreshRadioProgramXml(force: true)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sortedGuides.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    if engine.radioXmlLoading {
                        ProgressView()
                        Text("radiko XML から番組表を取得中...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("番組表データがありません")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    // Station sidebar
                    List(sortedGuides, id: \.stationId, selection: $ui.selectedStationId) { guide in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(guide.stationName)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                if matchingPreset(for: guide.stationId) != nil {
                                    Image(systemName: "antenna.radiowaves.left.and.right")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                }
                            }
                            if let cur = guide.currentProgram(at: ui.nowTick) {
                                Text(cur.title)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(guide.stationId)
                    }
                    .frame(width: 240)

                    Divider()

                    // Station programs
                    if let guide = selectedGuide {
                        VStack(spacing: 0) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(guide.stationName)
                                        .font(.title3.bold())
                                    Text("\(guide.programs.count) 番組")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let preset = matchingPreset(for: guide.stationId) {
                                    Button {
                                        audioEngine.reset()
                                        engine.tuneRadio(
                                            freqHz: preset.freqHz,
                                            mode: preset.mode,
                                            band: preset.band,
                                            stationName: preset.name
                                        )
                                        dismiss()
                                    } label: {
                                        Label("この局を選局 (\(preset.frequencyLabel))", systemImage: "dot.radiowaves.left.and.right")
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .padding(12)

                            Divider()

                            List(guide.programs) { prog in
                                let onAir = prog.isOnAir(at: ui.nowTick)
                                let preset = matchingPreset(for: guide.stationId)
                                let isReserved = preset.map {
                                    engine.isRadioProgramReserved(freqHz: $0.freqHz, startTime: prog.startTime)
                                } ?? false
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Text(prog.timeRangeString)
                                            .font(.caption.monospacedDigit().bold())
                                            .foregroundStyle(onAir ? .red : .secondary)
                                        if onAir {
                                            Text("放送中")
                                                .font(.caption2.bold())
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.red, in: Capsule())
                                        }
                                        if isReserved {
                                            Text("予約済")
                                                .font(.caption2.bold())
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.blue, in: Capsule())
                                        }
                                        Spacer()
                                        if let preset, prog.endTime > ui.nowTick {
                                            Button {
                                                engine.toggleRadioReservation(preset: preset, program: prog)
                                            } label: {
                                                Label(
                                                    isReserved ? "予約解除" : "録音予約",
                                                    systemImage: isReserved ? "clock.badge.xmark" : "clock.badge.plus"
                                                )
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .tint(isReserved ? .red : .accentColor)
                                        }
                                    }

                                    Text(prog.title)
                                        .font(.callout.bold())

                                    if !prog.performer.isEmpty {
                                        Text("出演: \(prog.performer)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    if !prog.description.isEmpty {
                                        Text(prog.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(.vertical, 4)
                                .listRowBackground(onAir ? Color.accentColor.opacity(0.08) : Color.clear)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 820, height: 580)
        .onAppear {
            ui.nowTick = Date()
            if let cur = engine.currentRadioGuide() {
                ui.selectedStationId = cur.stationId
            } else {
                ui.selectedStationId = sortedGuides.first?.stationId
            }
        }
    }
}
