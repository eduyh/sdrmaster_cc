import AppKit
import SDRMasterCore
import SwiftUI

private final class SettingsDraftState: ObservableObject {
    @Published var draft: ReceiverSettings = ReceiverSettings.load()
    @Published var gridText: String = ""
}

struct SettingsView: View {
    @ObservedObject var engine: ReceiverEngine
    @StateObject private var ui = SettingsDraftState()

    var body: some View {
        Form {
            Section("RTL-SDR デバイス（複数挿し対応）") {
                HStack {
                    Text("検出デバイス: \(engine.devices.count) 台")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button("更新") {
                        engine.refreshDevices()
                    }
                }

                if !engine.devices.isEmpty {
                    ForEach(engine.devices) { dev in
                        HStack {
                            Text("#\(dev.index)")
                                .font(.caption.monospacedDigit().bold())
                                .foregroundStyle(.secondary)
                            Text(dev.displayLabel)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            if engine.activeDeviceIndex == dev.index {
                                Text("使用中")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }

                Picker("メイン / ワンセグ用", selection: $ui.draft.selectedDeviceKey) {
                    Text("自動").tag("")
                    ForEach(engine.devices) { dev in
                        Text("#\(dev.index) \(dev.displayLabel)").tag(dev.selectionKey)
                    }
                }

                Picker("ラジオ用", selection: $ui.draft.radioDeviceKey) {
                    Text("自動（Blog V4 優先）").tag("")
                    ForEach(engine.devices) { dev in
                        Text("#\(dev.index) \(dev.displayLabel)").tag(dev.selectionKey)
                    }
                }

                Picker("裏録画 / 予約録画用", selection: $ui.draft.backgroundDeviceKey) {
                    Text("自動（空きドングル優先）").tag("")
                    ForEach(engine.devices) { dev in
                        Text("#\(dev.index) \(dev.displayLabel)").tag(dev.selectionKey)
                    }
                }

                Toggle("Bias-T 4.5V 給電（対応アクティブアンテナ使用時のみ）", isOn: $ui.draft.biasTeeEnabled)

                Toggle("自動ゲイン制御 (AGC)", isOn: $ui.draft.autoGain)

                if !ui.draft.autoGain {
                    if !engine.supportedGainsTenthDb.isEmpty {
                        Picker("手動ゲイン", selection: $ui.draft.manualGainTenthDb) {
                            ForEach(engine.supportedGainsTenthDb, id: \.self) { g in
                                Text(String(format: "%.1f dB", Double(g) / 10.0)).tag(g)
                            }
                        }
                    } else {
                        HStack {
                            Text("手動ゲイン")
                            Slider(
                                value: Binding(
                                    get: { Double(ui.draft.manualGainTenthDb) / 10.0 },
                                    set: { ui.draft.manualGainTenthDb = Int(($0 * 10.0).rounded()) }
                                ),
                                in: -10...50,
                                step: 0.5
                            )
                            Text(String(format: "%.1f dB", Double(ui.draft.manualGainTenthDb) / 10.0))
                                .monospacedDigit()
                                .frame(width: 58, alignment: .trailing)
                        }
                    }
                }

                Stepper(value: $ui.draft.ppmCorrection, in: -150...150) {
                    HStack {
                        Text("周波数補正 (PPM)")
                        Spacer()
                        Text("\(ui.draft.ppmCorrection) ppm")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Text("※ 上記は既定値です。接続中ドングルごとの RF ゲイン / PPM 補正は画面上部バーの「RF/PPM」ボタンからライブ調整でき、ドングル別に保存されます。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if !ui.draft.perDeviceRfProfiles.isEmpty {
                    Button("ドングル別 RF/PPM 設定を初期化 (\(ui.draft.perDeviceRfProfiles.count)台)") {
                        ui.draft.perDeviceRfProfiles.removeAll()
                    }
                    .controlSize(.small)
                }

                Toggle("I/Q スペクトル反転（互換モード）", isOn: $ui.draft.invertIQ)
            }

            Section("録画設定") {
                Picker("保存形式", selection: $ui.draft.recordingFormat) {
                    ForEach(RecordingFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }

                HStack {
                    Text("保存先フォルダ")
                    Spacer()
                    Text(ui.draft.recordingDirectoryPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("選択...") {
                        pickFolder()
                    }
                }

                Toggle("録画時に字幕ファイル (.srt) を同時出力", isOn: $ui.draft.exportSubtitleSrt)
                Toggle("予約録画は視聴せずバックグラウンド録画（省電力・無音）", isOn: $ui.draft.headlessReservationDefault)
            }

            Section("映像表示（滑らか補間）") {
                Picker("フレーム補間", selection: Binding(
                    get: { min(max(ui.draft.videoInterpMode, 0), 1) },
                    set: { ui.draft.videoInterpMode = $0 }
                )) {
                    Text("OFF（原画 15 fps）").tag(0)
                    Text("滑らか（30 fps 動き補償）").tag(1)
                }
                Text("動き補償（FFmpeg minterpolate）でワンセグ 15 fps 映像を 30 fps に補間します。録画ファイルは原画無劣化のままです。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section("字幕表示（ARIB STD-B24）") {
                Toggle("字幕をオーバーレイ表示", isOn: $ui.draft.showCaptions)
                HStack {
                    Text("文字サイズ")
                    Slider(value: $ui.draft.captionFontSize, in: 14...32, step: 1)
                    Text("\(Int(ui.draft.captionFontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }

            Section("自局位置 (QTH / レーダー中心)") {
                Toggle("起動時に現在地を自動取得", isOn: $ui.draft.stationAutoLocateOnLaunch)

                HStack(spacing: 8) {
                    Text("グリッドロケータ")
                    Spacer()
                    TextField("例: PM95vq", text: $ui.gridText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .multilineTextAlignment(.center)
                        .onSubmit {
                            if engine.applyStationGridLocator(ui.gridText) {
                                ui.draft = engine.settings
                                ui.gridText = engine.settings.stationGridLocator
                            }
                        }
                    Button("適用") {
                        if engine.applyStationGridLocator(ui.gridText) {
                            ui.draft = engine.settings
                            ui.gridText = engine.settings.stationGridLocator
                        }
                    }
                    .controlSize(.small)
                    Button {
                        engine.requestStationLocation(userInitiated: true)
                    } label: {
                        HStack(spacing: 4) {
                            if engine.isLocatingStation {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "location.fill")
                            }
                            Text("現在地を取得")
                        }
                    }
                    .controlSize(.small)
                    .disabled(engine.isLocatingStation)
                }

                HStack {
                    if ui.draft.hasStationLocation {
                        Text(String(format: "設定中: %@ (%.4f°, %.4f°)%@",
                                    ui.draft.stationGridLocator,
                                    ui.draft.stationLatitude,
                                    ui.draft.stationLongitude,
                                    ui.draft.stationLocationManual ? " [手動]" : " [GPS]"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("未設定（レーダーは受信局の平均座標を中心に表示）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if !engine.locationStatus.isEmpty {
                    Text(engine.locationStatus)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("ラジオ設定（FM / AM / 短波）") {
                Toggle("番組情報をネット取得（radiko XML）", isOn: $ui.draft.radioProgramXmlEnabled)
                if ui.draft.radioProgramXmlEnabled {
                    Picker("番組表エリア", selection: $ui.draft.radioProgramAreaId) {
                        ForEach(RadikoArea.all) { area in
                            Text(area.name).tag(area.id)
                        }
                    }
                }
                Picker("録音形式", selection: $ui.draft.radioRecordingFormat) {
                    ForEach(RadioAudioFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                Picker("短波/AM ダイレクトサンプリング", selection: $ui.draft.radioDirectSamplingMode) {
                    Text("Q-ADC（推奨）").tag(2)
                    Text("I-ADC").tag(1)
                    Text("OFF（アップコンバータ使用時）").tag(0)
                }
                Stepper(value: Binding(
                    get: { ui.draft.radioUpconverterOffsetHz / 1_000_000 },
                    set: { ui.draft.radioUpconverterOffsetHz = $0 * 1_000_000 }
                ), in: 0...200) {
                    HStack {
                        Text("アップコンバータ LO")
                        Spacer()
                        Text("\(ui.draft.radioUpconverterOffsetHz / 1_000_000) MHz")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 580)
        .onAppear {
            ui.draft = engine.settings
            ui.gridText = engine.settings.stationGridLocator
            engine.refreshDevices()
        }
        .onChange(of: engine.settings.stationGridLocator) { _, newGrid in
            if ui.draft.stationGridLocator != newGrid {
                ui.draft.stationLatitude = engine.settings.stationLatitude
                ui.draft.stationLongitude = engine.settings.stationLongitude
                ui.draft.stationGridLocator = newGrid
                ui.draft.hasStationLocation = engine.settings.hasStationLocation
                ui.draft.stationLocationManual = engine.settings.stationLocationManual
                ui.gridText = newGrid
            }
        }
        .onChange(of: ui.draft) { _, newValue in
            engine.applySettings(newValue)
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = ui.draft.recordingDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            ui.draft.recordingDirectoryPath = url.path
        }
    }
}
