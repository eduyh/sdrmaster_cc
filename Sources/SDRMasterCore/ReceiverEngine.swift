import CIsdbtDemod
import CoreGraphics
import Foundation

public struct ScanProgress: Equatable, Sendable {
    public var isScanning: Bool = false
    public var currentChannel: Int = 13
    public var startChannel: Int = 13
    public var endChannel: Int = 52
    public var statusText: String = ""
    public var foundChannels: [ChannelEntry] = []

    public init() {}

    public var fraction: Double {
        let total = max(1, endChannel - startChannel + 1)
        return Double(max(0, currentChannel - startChannel)) / Double(total)
    }
}

public struct EpgRefreshProgress: Equatable, Sendable {
    public var isRefreshing: Bool = false
    public var completed: Int = 0
    public var total: Int = 0
    public var currentChannel: Int = 0
    public var statusText: String = ""

    public init(
        isRefreshing: Bool = false,
        completed: Int = 0,
        total: Int = 0,
        currentChannel: Int = 0,
        statusText: String = ""
    ) {
        self.isRefreshing = isRefreshing
        self.completed = completed
        self.total = total
        self.currentChannel = currentChannel
        self.statusText = statusText
    }

    public var fraction: Double {
        guard total > 0 else { return 0 }
        return Double(completed) / Double(total)
    }
}

/// Core orchestrator connecting RTL-SDR -> ISDB-T 1seg Demod / Radio Demod -> TS Parser / EPG / Reservations / Recorders / FFmpeg MediaPlayer.
@MainActor
public final class ReceiverEngine: ObservableObject {
    @Published public var appMode: AppMode = .tv
    @Published public var devices: [SdrDeviceInfo] = []
    @Published public var supportedGainsTenthDb: [Int] = []
    @Published public var activeDeviceIndex: Int? = nil
    @Published public var activeDeviceKey: String = ""
    @Published public var activeDeviceLabel: String = ""
    @Published public var activeDeviceIsBlogV4: Bool = false
    @Published public var activeEffectiveGainTenthDb: Int? = nil
    @Published public var channels: [ChannelEntry] = ChannelStore.load()
    @Published public var settings: ReceiverSettings = ReceiverSettings.load()

    // TV state
    @Published public var isReceiving: Bool = false
    @Published public var currentChannel: Int? = nil
    @Published public var telemetry = DemodTelemetry()
    @Published public var metadata = TsMetadataSnapshot()
    @Published public var currentCaption: CaptionMessage? = nil
    @Published public var recordingState = RecordingState()
    @Published public var headlessRecordings: [HeadlessRecordingInfo] = []
    @Published public var scanProgress = ScanProgress()
    @Published public var statusMessage: String = "待機中"
    @Published public var lastRecordedURL: URL? = nil
    @Published public var lastSubtitleURL: URL? = nil
    @Published public var videoSize: CGSize = .zero
    @Published public var outputFps: Double = 0

    // EPG & Reservations state
    @Published public var epgByChannel: [Int: [ProgramInfo]] = [:]
    @Published public var epgRefreshProgress = EpgRefreshProgress()
    @Published public var reservations: [RecordingReservation] = []
    @Published public var activeReservationId: UUID? = nil

    // Radio state
    @Published public var radioBand: RadioBand = .fm
    @Published public var radioMode: RadioMode = .wfm
    @Published public var radioFrequencyHz: UInt32 = 80_200_000
    @Published public var radioBandwidthHz: Float = 6000.0
    @Published public var radioIsPlaying: Bool = false
    @Published public var radioStatus = RadioTelemetry()
    @Published public var radioSpectrum: [Float] = Array(repeating: -90, count: 256)
    @Published public var radioDisplayMode: RfDisplayMode = .both
    @Published public var radioWaterfallImage: CGImage? = nil
    private var radioWfPixels: [UInt8] = []
    private var radioWfTickCount: Int = 0
    private let radioWfWidth: Int = 256
    private let radioWfHeight: Int = 100
    @Published public var radioPresets: [RadioStationPreset] = RadioPresetStore.load()
    @Published public var radioIsRecording: Bool = false
    @Published public var radioRecordingURL: URL? = nil
    @Published public var radioRecordingBytes: UInt64 = 0
    @Published public var radioRecordingStart: Date? = nil
    @Published public var radioRecordAutoStopMinutes: Int = 0
    @Published public var radioRecordStopAt: Date? = nil
    @Published public var radioCurrentStationName: String = ""
    @Published public var radioScanProgress = RadioScanProgress()
    @Published public var radioReservations: [RadioReservation] = []
    @Published public var activeRadioReservationId: UUID? = nil
    @Published public var headlessRadioRecordings: [HeadlessRadioRecordingInfo] = []

    // Opt-in radiko XML radio program guide state
    @Published public var radioGuidesByStationId: [String: RadioStationGuide] = [:]
    @Published public var radioResolvedAreaId: String = ""
    @Published public var radioXmlLoading: Bool = false
    @Published public var radioXmlLastUpdated: Date? = nil
    @Published public var radioXmlError: String? = nil

    // Station QTH location state
    @Published public var isLocatingStation: Bool = false
    @Published public var locationStatus: String = ""
    private let locationManager = StationLocationManager()

    /// Low-latency video frame hook (called on presenter thread).
    public var onVideoFrame: ((CGImage, Double) -> Void)?
    /// Low-latency audio PCM hook (48 kHz stereo interleaved Float32, called on decoder/radio thread).
    public var onAudioSamples: ((UnsafePointer<Float>, Int) -> Void)?
    /// Live settings propagation hook (for DataDecoderEngine when active).
    public var onSettingsApplied: ((ReceiverSettings) -> Void)?

    // Native handles
    private let sdrSource: OpaquePointer
    private let demod: OpaquePointer
    private let radioDemod: OpaquePointer
    private let player: OpaquePointer
    private let tsParser = TransportStreamParser()
    private let captionDecoder = AribCaptionDecoder()
    private let recorder = TsRecorder()
    private let liveSrtWriter = SubtitleSrtWriter()
    private let radioRecorder = RadioRecorder()
    private let epgStore = EpgStore()
    private let reservationManager = ReservationManager()
    private let radioReservationManager = RadioReservationManager()
    private var headlessSessions: [UUID: HeadlessRecorderSession] = [:]
    private var headlessRadioSessions: [UUID: HeadlessRadioRecorderSession] = [:]
    private var dataDeviceIndices: Set<Int> = []

    private var telemetryTimer: Timer?
    private var reservationTimer: Timer?
    private var radioTimer: Timer?
    private var scanTask: Task<Void, Never>?
    private var radioScanTask: Task<Void, Never>?
    private var epgTask: Task<Void, Never>?
    private var radioXmlTask: Task<Void, Never>?
    private var radioXmlTimer: Timer?
    private var sleepActivity: NSObjectProtocol?
    private var currentDirectSamplingMode: Int = 0

    // Nonisolated bridging box for C callbacks
    private final class CallbackBridge: @unchecked Sendable {
        let demod: OpaquePointer
        let radioDemod: OpaquePointer
        let player: OpaquePointer
        let tsParser: TransportStreamParser
        let recorder: TsRecorder
        let radioRecorder: RadioRecorder
        var useRadioMode: Bool = false
        var muteRadioAudio: Bool = false
        var onVideoFrame: ((CGImage, Double) -> Void)?
        var onAudioSamples: ((UnsafePointer<Float>, Int) -> Void)?
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        init(
            demod: OpaquePointer,
            radioDemod: OpaquePointer,
            player: OpaquePointer,
            tsParser: TransportStreamParser,
            recorder: TsRecorder,
            radioRecorder: RadioRecorder
        ) {
            self.demod = demod
            self.radioDemod = radioDemod
            self.player = player
            self.tsParser = tsParser
            self.recorder = recorder
            self.radioRecorder = radioRecorder
        }
    }

    private var bridge: CallbackBridge!

    public init() {
        self.sdrSource = rtlsdr_src_create()
        self.demod = isdbt_demod_create()
        self.radioDemod = radio_demod_create()
        self.player = media_player_create()
        self.bridge = CallbackBridge(
            demod: demod,
            radioDemod: radioDemod,
            player: player,
            tsParser: tsParser,
            recorder: recorder,
            radioRecorder: radioRecorder
        )

        self.epgByChannel = epgStore.byChannel
        self.reservationManager.pruneOld()
        self.reservations = reservationManager.items
        self.radioReservationManager.pruneOld()
        self.radioReservations = radioReservationManager.items

        isdbt_demod_configure_input(demod, 2048000.0, 250000.0)
        isdbt_demod_set_invert_iq(demod, settings.invertIQ)
        media_player_set_interp_mode(player, MediaInterpMode(rawValue: UInt32(settings.videoInterpMode)))

        let bridgePtr = Unmanaged.passUnretained(bridge).toOpaque()
        isdbt_demod_set_ts_callback(demod, { pktPtr, ud in
            guard let pktPtr, let ud else { return }
            let b = Unmanaged<CallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let buf = UnsafeBufferPointer(start: pktPtr, count: 188)
            b.tsParser.feedPacket(buf)
            b.recorder.feedTsPacket(buf)
            media_player_push_ts(b.player, pktPtr, 188)
        }, bridgePtr)

        radio_demod_set_audio_callback(radioDemod, { pcm, numFrames, ud in
            guard let pcm, let ud, numFrames > 0 else { return }
            let b = Unmanaged<CallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            if b.muteRadioAudio { return }
            b.radioRecorder.feedStereoFloat32(pcm, frameCount: Int(numFrames))
            b.onAudioSamples?(pcm, Int(numFrames))
        }, bridgePtr)

        tsParser.onMetadataUpdated = { [weak self] snap in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.metadata = snap
                if let ch = self.currentChannel {
                    if !snap.serviceName.isEmpty {
                        self.upsertChannel(ChannelEntry(
                            uhfChannel: ch,
                            stationName: snap.serviceName,
                            lastProgramTitle: snap.presentProgram?.title ?? "",
                            signalSnrDb: self.telemetry.snrDb
                        ))
                    }
                    var programs = snap.schedulePrograms
                    if let p = snap.presentProgram { programs.append(p) }
                    if let f = snap.followingProgram { programs.append(f) }
                    if self.epgStore.merge(channel: ch, programs: programs) {
                        self.epgByChannel = self.epgStore.byChannel
                    }
                }
            }
        }

        tsParser.onCaptionPesPacket = { [weak self] pes in
            self?.captionDecoder.feedPesPacket(pes)
        }

        captionDecoder.onCaption = { [weak self] msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentCaption = msg
                if self.recordingState.isRecording && self.settings.exportSubtitleSrt {
                    self.liveSrtWriter.recordCaption(msg)
                    self.recordingState.subtitleCount = self.liveSrtWriter.cueCount
                }
            }
        }

        recorder.onStateChanged = { [weak self] st in
            Task { @MainActor [weak self] in
                self?.recordingState = st
                if !st.isRecording, let url = st.outputURL {
                    self?.lastRecordedURL = url
                }
                self?.updateSleepAssertion()
            }
        }

        radioRecorder.onStateChanged = { [weak self] active, url, bytes, start in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.radioIsRecording = active
                self.radioRecordingURL = url
                self.radioRecordingBytes = bytes
                self.radioRecordingStart = start
                if !active, let url {
                    self.lastRecordedURL = url
                }
                self.updateSleepAssertion()
            }
        }

        refreshDevices()
        startReservationTimer()
        wireLocationCallbacks()
        if settings.radioProgramXmlEnabled {
            startRadioXmlTimer()
            refreshRadioProgramXml(force: true)
        }
    }

    deinit {
        telemetryTimer?.invalidate()
        reservationTimer?.invalidate()
        radioTimer?.invalidate()
        radioXmlTimer?.invalidate()
        scanTask?.cancel()
        epgTask?.cancel()
        radioXmlTask?.cancel()
        for (_, session) in headlessSessions {
            _ = session.stop()
        }
        headlessSessions.removeAll()
        for (_, session) in headlessRadioSessions {
            _ = session.stop()
        }
        headlessRadioSessions.removeAll()
        if let act = sleepActivity {
            ProcessInfo.processInfo.endActivity(act)
        }
        media_player_stop(player)
        rtlsdr_src_close(sdrSource)
        isdbt_demod_destroy(demod)
        radio_demod_destroy(radioDemod)
        media_player_destroy(player)
        rtlsdr_src_destroy(sdrSource)
    }

    public func syncMediaCallbacks() {
        bridge.onVideoFrame = onVideoFrame
        bridge.onAudioSamples = onAudioSamples
    }

    public func switchMode(_ mode: AppMode) {
        guard appMode != mode else { return }
        if mode == .radio {
            if recordingState.isRecording { stopRecording() }
            stopReceiving()
            appMode = .radio
            bridge.useRadioMode = true
            statusMessage = "ラジオモード準備完了"
            if settings.radioProgramXmlEnabled {
                let stale = radioXmlLastUpdated.map { Date().timeIntervalSince($0) > 900 } ?? true
                if radioGuidesByStationId.isEmpty || stale {
                    refreshRadioProgramXml()
                }
            }
        } else if mode == .data {
            appMode = .data
            statusMessage = "データ受信モード準備完了"
        } else if mode == .amateur {
            appMode = .amateur
            statusMessage = "アマチュア無線モード準備完了"
        } else if mode == .other {
            appMode = .other
            statusMessage = "その他受信モード準備完了"
        } else {
            stopRadio()
            appMode = .tv
            bridge.useRadioMode = false
            statusMessage = "ワンセグ TV モード準備完了"
        }
    }

    /// Allocates an RTL-SDR device for DataDecoderEngine.
    /// On 2+ dongles, grabs a free dongle without interrupting TV/Radio.
    /// On 1 dongle, cleanly stops foreground TV/Radio and hands over the dongle.
    public func requestDeviceForData(preferBlogV4: Bool) -> (index: Int, key: String, label: String, isBlogV4: Bool, settings: ReceiverSettings)? {
        let busyWithMain = busyDeviceIndices(excludingMain: false)
        var targetIdx = resolveDeviceIndex(
            preferredKey: preferBlogV4 ? settings.radioDeviceKey : "",
            preferBlogV4: preferBlogV4,
            excluding: busyWithMain
        )

        if targetIdx == nil {
            let busyWithoutMain = busyDeviceIndices(excludingMain: true)
            if let fallback = resolveDeviceIndex(
                preferredKey: preferBlogV4 ? settings.radioDeviceKey : "",
                preferBlogV4: preferBlogV4,
                excluding: busyWithoutMain
            ) {
                if recordingState.isRecording { stopRecording() }
                if isReceiving { stopReceiving() }
                if radioIsPlaying { stopRadio() }
                closeMainDevice()
                targetIdx = fallback
            }
        }

        guard let idx = targetIdx else { return nil }
        dataDeviceIndices.insert(idx)
        let dev = devices.first(where: { $0.index == idx })
        let key = dev?.selectionKey ?? "idx:\(idx)"
        let label = dev?.displayLabel ?? "RTL-SDR #\(idx)"
        let isV4 = dev?.isBlogV4 ?? false
        return (idx, key, label, isV4, settings)
    }

    public func releaseDataDevice(index: Int) {
        dataDeviceIndices.remove(index)
    }

    nonisolated public static func listDevices() -> [SdrDeviceInfo] {
        var raw = Array(repeating: RtlDeviceInfo(), count: 16)
        let count = Int(rtlsdr_src_list_devices(&raw, 16))
        var result: [SdrDeviceInfo] = []
        for i in 0..<count {
            let r = raw[i]
            let name = withUnsafeBytes(of: r.name) { ptr in
                String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
            }
            let mfg = withUnsafeBytes(of: r.manufacturer) { ptr in
                String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
            }
            let prod = withUnsafeBytes(of: r.product) { ptr in
                String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
            }
            let ser = withUnsafeBytes(of: r.serial) { ptr in
                String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
            }
            result.append(SdrDeviceInfo(
                index: Int(r.index),
                name: name,
                manufacturer: mfg,
                product: prod,
                serial: ser,
                isBlogV4: r.is_blog_v4
            ))
        }
        return result
    }

    public func refreshDevices() {
        devices = Self.listDevices()
        if devices.isEmpty {
            statusMessage = "RTL-SDR デバイスが見つかりません"
        } else if !isReceiving && !radioIsPlaying && !scanProgress.isScanning {
            statusMessage = "準備完了: \(devices[0].displayLabel)"
        }
    }

    public func applySettings(_ newSettings: ReceiverSettings) {
        var clamped = newSettings
        clamped.videoInterpMode = min(max(clamped.videoInterpMode, 0), 1)
        let interpChanged = settings.videoInterpMode != clamped.videoInterpMode
        let stereoChanged = settings.radioStereoEnabled != clamped.radioStereoEnabled
        let biasTeeChanged = settings.biasTeeEnabled != clamped.biasTeeEnabled
        let xmlEnabledChanged = settings.radioProgramXmlEnabled != clamped.radioProgramXmlEnabled
        let xmlAreaChanged = settings.radioProgramAreaId != clamped.radioProgramAreaId
        settings = clamped
        settings.save()
        isdbt_demod_set_invert_iq(demod, settings.invertIQ)
        if interpChanged {
            media_player_set_interp_mode(player, MediaInterpMode(rawValue: UInt32(settings.videoInterpMode)))
        }
        if stereoChanged && radioIsPlaying {
            configureRadioDemod(ifHz: currentRadioIfHz())
        }
        if !clamped.radioProgramXmlEnabled {
            radioXmlTask?.cancel()
            radioXmlTask = nil
            radioXmlTimer?.invalidate()
            radioXmlTimer = nil
            radioXmlLoading = false
            radioXmlError = nil
        } else if xmlEnabledChanged || xmlAreaChanged {
            startRadioXmlTimer()
            refreshRadioProgramXml(force: true)
        }
        if rtlsdr_src_is_open(sdrSource) {
            let rf = settings.rfProfile(forKey: activeDeviceKey)
            if rf.autoGain {
                rtlsdr_src_set_gain_auto(sdrSource, true)
            } else {
                rtlsdr_src_set_gain_tenth_db(sdrSource, Int32(rf.manualGainTenthDb))
            }
            rtlsdr_src_set_ppm(sdrSource, Int32(rf.ppmCorrection))
            refreshEffectiveGain()
            if biasTeeChanged {
                rtlsdr_src_set_bias_tee(sdrSource, settings.biasTeeEnabled)
            }
        }
        onSettingsApplied?(settings)
    }

    private func refreshEffectiveGain() {
        guard rtlsdr_src_is_open(sdrSource) else {
            activeEffectiveGainTenthDb = nil
            return
        }
        let g = Int(rtlsdr_src_get_effective_gain_tenth_db(sdrSource))
        activeEffectiveGainTenthDb = g >= 0 ? g : nil
    }

    public func updateRfProfile(_ profile: DeviceRfProfile, forKey key: String) {
        var s = settings
        s.setRfProfile(profile, forKey: key)
        applySettings(s)
    }

    public func setVideoInterpMode(_ mode: Int) {
        var s = settings
        s.videoInterpMode = min(max(mode, 0), 1)
        applySettings(s)
    }

    private func busyDeviceIndices(excludingMain: Bool = false) -> Set<Int> {
        var busy = Set(headlessSessions.values.map { $0.deviceIndex })
        busy.formUnion(headlessRadioSessions.values.map { $0.deviceIndex })
        busy.formUnion(dataDeviceIndices)
        if !excludingMain, rtlsdr_src_is_open(sdrSource), let mainIdx = activeDeviceIndex {
            busy.insert(mainIdx)
        }
        return busy
    }

    private func resolveDeviceIndex(preferredKey: String, preferBlogV4: Bool, excluding: Set<Int>) -> Int? {
        devices = Self.listDevices()
        let available = devices.filter { !excluding.contains($0.index) }
        guard !available.isEmpty else { return nil }

        if !preferredKey.isEmpty {
            if let exact = available.first(where: { $0.selectionKey == preferredKey }) {
                return exact.index
            }
            // Fallback match by serial prefix if USB index shifted
            if preferredKey.hasPrefix("sn:") {
                let sn = String(preferredKey.dropFirst(3).split(separator: "#").first ?? "")
                if !sn.isEmpty, let bySn = available.first(where: { $0.serial == sn }) {
                    return bySn.index
                }
            }
        }
        if preferBlogV4, let v4 = available.first(where: { $0.isBlogV4 }) {
            return v4.index
        }
        return available.first?.index
    }

    private func closeMainDevice() {
        rtlsdr_src_close(sdrSource)
        activeDeviceIndex = nil
        activeDeviceKey = ""
        activeDeviceLabel = ""
        activeDeviceIsBlogV4 = false
        activeEffectiveGainTenthDb = nil
        currentDirectSamplingMode = 0
    }

    private func ensureDeviceOpen(forMode mode: AppMode = .tv) -> Bool {
        let headlessBusy = busyDeviceIndices(excludingMain: true)
        let preferredKey = (mode == .radio) ? settings.radioDeviceKey : settings.selectedDeviceKey
        let preferV4 = (mode == .radio)

        guard let targetIdx = resolveDeviceIndex(
            preferredKey: preferredKey,
            preferBlogV4: preferV4,
            excluding: headlessBusy
        ) else {
            if devices.isEmpty {
                statusMessage = "RTL-SDR が接続されていません"
            } else {
                statusMessage = "空いている RTL-SDR デバイスがありません（裏録画中）"
            }
            return false
        }

        if rtlsdr_src_is_open(sdrSource) {
            if activeDeviceIndex == targetIdx {
                return true
            }
            // Switch dongle cleanly
            closeMainDevice()
        }

        let rc = rtlsdr_src_open(sdrSource, Int32(targetIdx))
        if rc != 0 {
            statusMessage = "RTL-SDR #\(targetIdx) オープン失敗 (code \(rc))"
            return false
        }
        currentDirectSamplingMode = 0
        activeDeviceIndex = targetIdx
        activeDeviceKey = devices.first(where: { $0.index == targetIdx })?.selectionKey ?? "idx:\(targetIdx)"
        activeDeviceIsBlogV4 = rtlsdr_src_is_blog_v4(sdrSource)
        if let info = devices.first(where: { $0.index == targetIdx }) {
            activeDeviceLabel = info.displayLabel
        } else {
            activeDeviceLabel = "RTL-SDR #\(targetIdx)" + (activeDeviceIsBlogV4 ? " [Blog V4]" : "")
        }

        var gains = Array(repeating: Int32(0), count: 64)
        let gCount = Int(rtlsdr_src_get_gains(sdrSource, &gains, 64))
        supportedGainsTenthDb = gains.prefix(max(0, gCount)).map { Int($0) }

        let rf = settings.rfProfile(forKey: activeDeviceKey)
        if rf.autoGain {
            rtlsdr_src_set_gain_auto(sdrSource, true)
        } else {
            rtlsdr_src_set_gain_tenth_db(sdrSource, Int32(rf.manualGainTenthDb))
        }
        rtlsdr_src_set_ppm(sdrSource, Int32(rf.ppmCorrection))
        refreshEffectiveGain()
        if settings.biasTeeEnabled {
            rtlsdr_src_set_bias_tee(sdrSource, true)
        }
        return true
    }

    private func startRtlAsyncIfNeeded() {
        let bridgePtr = Unmanaged.passUnretained(bridge).toOpaque()
        if !rtlsdr_src_is_running(sdrSource) {
            rtlsdr_src_start(sdrSource, { buf, len, ud in
                guard let buf, let ud else { return }
                let b = Unmanaged<CallbackBridge>.fromOpaque(ud).takeUnretainedValue()
                if b.useRadioMode {
                    radio_demod_feed_iq_u8(b.radioDemod, buf, len)
                } else {
                    isdbt_demod_feed_iq_u8(b.demod, buf, len)
                }
            }, bridgePtr)
        }
    }

    // MARK: - TV Reception

    public func tune(channel uhfCh: Int) {
        guard (13...52).contains(uhfCh) else { return }
        if appMode == .radio {
            stopRadio()
            appMode = .tv
        }
        if scanProgress.isScanning { cancelScan() }
        if epgRefreshProgress.isRefreshing { cancelEpgRefresh() }
        if recordingState.isRecording && activeReservationId == nil {
            stopRecording()
        }
        guard ensureDeviceOpen(forMode: .tv) else { return }

        if currentDirectSamplingMode != 0 {
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            currentDirectSamplingMode = 0
        }
        bridge.useRadioMode = false
        syncMediaCallbacks()
        currentChannel = uhfCh
        metadata = TsMetadataSnapshot()
        currentCaption = nil
        tsParser.reset()
        captionDecoder.reset()
        isdbt_demod_reset(demod)
        isdbt_demod_configure_input(demod, 2048000.0, 250000.0)
        isdbt_demod_set_invert_iq(demod, settings.invertIQ)
        media_player_set_interp_mode(player, MediaInterpMode(rawValue: UInt32(settings.videoInterpMode)))
        media_player_reset(player)

        let rc = rtlsdr_src_tune_channel(sdrSource, Int32(uhfCh))
        guard rc == 0 else {
            statusMessage = "選局失敗: UHF \(uhfCh)ch (code \(rc))"
            return
        }
        usleep(50_000)
        isdbt_demod_reset(demod)

        startRtlAsyncIfNeeded()

        let bridgePtr = Unmanaged.passUnretained(bridge).toOpaque()
        media_player_start(player, { bgra, w, h, stride, pts, ud in
            guard let bgra, let ud, w > 0, h > 0 else { return }
            let b = Unmanaged<CallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let byteCount = Int(stride) * Int(h)
            let data = Data(bytes: bgra, count: byteCount)
            guard let provider = CGDataProvider(data: data as CFData) else { return }
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            guard let img = CGImage(
                width: Int(w),
                height: Int(h),
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: Int(stride),
                space: b.colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            ) else { return }
            b.onVideoFrame?(img, pts)
        }, { pcm, numFrames, _, ud in
            guard let pcm, let ud, numFrames > 0 else { return }
            let b = Unmanaged<CallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onAudioSamples?(pcm, Int(numFrames))
        }, bridgePtr)

        isReceiving = true
        statusMessage = "UHF \(uhfCh)ch 受信中..."
        startTelemetryTimer()
    }

    public func stopReceiving() {
        if recordingState.isRecording {
            stopRecording()
        }
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        media_player_stop(player)
        if !radioIsPlaying && !scanProgress.isScanning && !epgRefreshProgress.isRefreshing {
            closeMainDevice()
        }
        isReceiving = false
        currentCaption = nil
        telemetry = DemodTelemetry()
        videoSize = .zero
        outputFps = 0
        statusMessage = "停止しました"
    }

    public func toggleRecording() {
        if recordingState.isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    public func startRecording(formatOverride: RecordingFormat? = nil, titleOverride: String? = nil) {
        guard let ch = currentChannel else { return }
        let fmt = formatOverride ?? settings.recordingFormat
        let progTitle = titleOverride ?? metadata.presentProgram?.title ?? ""
        let name = TsRecorder.makeFilename(
            channel: ch,
            stationName: metadata.serviceName,
            programTitle: progTitle,
            format: fmt
        )
        let url = settings.recordingDirectoryURL.appendingPathComponent(name)
        do {
            try recorder.start(outputURL: url, format: fmt)
            if settings.exportSubtitleSrt {
                liveSrtWriter.start(mediaURL: url)
            }
            statusMessage = "録画中: \(url.lastPathComponent)"
        } catch {
            statusMessage = "録画開始エラー: \(error.localizedDescription)"
        }
    }

    public func stopRecording() {
        let srtURL = liveSrtWriter.finish()
        if let url = recorder.stop() {
            lastRecordedURL = url
            lastSubtitleURL = srtURL
            if let resId = activeReservationId {
                reservationManager.updateStatus(
                    id: resId,
                    status: .completed,
                    savedFilePath: url.path,
                    subtitleFilePath: srtURL?.path
                )
                reservations = reservationManager.items
                activeReservationId = nil
            }
            let srtSuffix = (srtURL != nil) ? " (+字幕.srt)" : ""
            statusMessage = "録画保存完了: \(url.lastPathComponent)\(srtSuffix)"
        }
    }

    // MARK: - Headless Background Recording (Multi-Dongle or Single-Dongle)

    public func startHeadlessRecording(
        channel: Int,
        stationName: String = "",
        programTitle: String = "",
        format: RecordingFormat? = nil,
        reservationId: UUID? = nil
    ) {
        guard (13...52).contains(channel) else { return }
        let fmt = format ?? settings.recordingFormat

        // Prefer a free dongle first so current TV/Radio playback is uninterrupted.
        var targetIdx = resolveDeviceIndex(
            preferredKey: settings.backgroundDeviceKey,
            preferBlogV4: false,
            excluding: busyDeviceIndices(excludingMain: false)
        )

        if targetIdx == nil {
            // Single-dongle fallback: stop foreground viewing/radio silently to free the device.
            let busyWithoutMain = busyDeviceIndices(excludingMain: true)
            if let fallback = resolveDeviceIndex(
                preferredKey: settings.backgroundDeviceKey,
                preferBlogV4: false,
                excluding: busyWithoutMain
            ) {
                if isReceiving { stopReceiving() }
                if radioIsPlaying { stopRadio() }
                closeMainDevice()
                targetIdx = fallback
            }
        }

        guard let devIdx = targetIdx else {
            statusMessage = "空いている RTL-SDR デバイスがありません"
            if let resId = reservationId {
                reservationManager.updateStatus(id: resId, status: .failed, errorMessage: "空きSDRなし")
                reservations = reservationManager.items
            }
            return
        }

        let devLabel = devices.first(where: { $0.index == devIdx })?.displayLabel ?? "RTL-SDR #\(devIdx)"
        let resolvedStation = stationName.isEmpty
            ? (channels.first(where: { $0.uhfChannel == channel })?.displayName ?? "UHF \(channel)ch")
            : stationName

        let session = HeadlessRecorderSession(
            deviceIndex: devIdx,
            deviceLabel: devLabel,
            channel: channel,
            stationName: resolvedStation,
            programTitle: programTitle,
            format: fmt,
            reservationId: reservationId
        )

        session.onUpdate = { [weak self] info in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.headlessSessions[info.id] == nil { return }
                if let idx = self.headlessRecordings.firstIndex(where: { $0.id == info.id }) {
                    self.headlessRecordings[idx] = info
                } else {
                    self.headlessRecordings.append(info)
                }
            }
        }

        do {
            let devKey = devices.first(where: { $0.index == devIdx })?.selectionKey ?? "idx:\(devIdx)"
            try session.start(outputDirectory: settings.recordingDirectoryURL, settings: settings, deviceKey: devKey)
            headlessSessions[session.id] = session
            headlessRecordings.append(session.currentInfo())
            if let resId = reservationId {
                reservationManager.updateStatus(id: resId, status: .recording)
                reservations = reservationManager.items
            }
            statusMessage = "裏録画開始: ch\(channel) \(resolvedStation) (SDR #\(devIdx))"
            updateSleepAssertion()
        } catch {
            statusMessage = "裏録画開始エラー: \(error.localizedDescription)"
            if let resId = reservationId {
                reservationManager.updateStatus(id: resId, status: .failed, errorMessage: error.localizedDescription)
                reservations = reservationManager.items
            }
        }
    }

    public func stopHeadlessRecording(id: UUID) {
        guard let session = headlessSessions.removeValue(forKey: id) else { return }
        let info = session.currentInfo()
        let result = session.stop()
        headlessRecordings.removeAll { $0.id == id }

        if let mediaURL = result.mediaURL {
            lastRecordedURL = mediaURL
        }
        if let srtURL = result.subtitleURL {
            lastSubtitleURL = srtURL
        }
        if let resId = info.reservationId {
            reservationManager.updateStatus(
                id: resId,
                status: result.mediaURL != nil ? .completed : .failed,
                savedFilePath: result.mediaURL?.path,
                subtitleFilePath: result.subtitleURL?.path,
                errorMessage: result.mediaURL == nil ? (info.errorMessage ?? "ファイルが生成されませんでした") : nil
            )
            reservations = reservationManager.items
        }

        if let url = result.mediaURL {
            let srtSuffix = (result.subtitleURL != nil) ? " (+字幕.srt)" : ""
            statusMessage = "裏録画完了: \(url.lastPathComponent)\(srtSuffix)"
        } else {
            statusMessage = "裏録画停止"
        }
        updateSleepAssertion()
    }

    // MARK: - Headless Background Radio Recording (Multi-Dongle or Single-Dongle)

    public func startHeadlessRadioRecording(
        freqHz: UInt32,
        band: RadioBand,
        mode: RadioMode,
        stationName: String = "",
        programTitle: String = "",
        format: RadioAudioFormat? = nil,
        reservationId: UUID? = nil
    ) {
        let fmt = format ?? settings.radioRecordingFormat
        let preferredKey = settings.backgroundDeviceKey.isEmpty ? settings.radioDeviceKey : settings.backgroundDeviceKey

        // Prefer a free dongle first so active viewing/listening is uninterrupted.
        var targetIdx = resolveDeviceIndex(
            preferredKey: preferredKey,
            preferBlogV4: true,
            excluding: busyDeviceIndices(excludingMain: false)
        )

        if targetIdx == nil {
            // Single-dongle fallback: stop foreground TV/Radio silently to free the device.
            let busyWithoutMain = busyDeviceIndices(excludingMain: true)
            if let fallback = resolveDeviceIndex(
                preferredKey: preferredKey,
                preferBlogV4: true,
                excluding: busyWithoutMain
            ) {
                if isReceiving { stopReceiving() }
                if radioIsPlaying { stopRadio() }
                closeMainDevice()
                targetIdx = fallback
            }
        }

        guard let devIdx = targetIdx else {
            statusMessage = "空いている RTL-SDR デバイスがありません"
            if let resId = reservationId {
                radioReservationManager.updateStatus(id: resId, status: .failed, errorMessage: "空きSDRなし")
                radioReservations = radioReservationManager.items
            }
            return
        }

        let dev = devices.first(where: { $0.index == devIdx })
        let devLabel = dev?.displayLabel ?? "RTL-SDR #\(devIdx)"
        let devIsBlogV4 = dev?.isBlogV4 ?? false
        let fLabel = band == .am ? "\(freqHz / 1000) kHz" : String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
        let resolvedStation = stationName.isEmpty ? fLabel : stationName

        let session = HeadlessRadioRecorderSession(
            deviceIndex: devIdx,
            deviceLabel: devLabel,
            isBlogV4: devIsBlogV4,
            freqHz: freqHz,
            band: band,
            mode: mode,
            stationName: resolvedStation,
            programTitle: programTitle,
            format: fmt,
            reservationId: reservationId
        )

        session.onUpdate = { [weak self] info in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.headlessRadioSessions[info.id] == nil { return }
                if let idx = self.headlessRadioRecordings.firstIndex(where: { $0.id == info.id }) {
                    self.headlessRadioRecordings[idx] = info
                } else {
                    self.headlessRadioRecordings.append(info)
                }
            }
        }

        do {
            let devKey = dev?.selectionKey ?? "idx:\(devIdx)"
            try session.start(outputDirectory: settings.recordingDirectoryURL, settings: settings, deviceKey: devKey)
            headlessRadioSessions[session.id] = session
            headlessRadioRecordings.append(session.currentInfo())
            if let resId = reservationId {
                radioReservationManager.updateStatus(id: resId, status: .recording)
                radioReservations = radioReservationManager.items
            }
            statusMessage = "ラジオ裏録音開始: \(resolvedStation) (\(fLabel), SDR #\(devIdx))"
            updateSleepAssertion()
        } catch {
            statusMessage = "ラジオ裏録音開始エラー: \(error.localizedDescription)"
            if let resId = reservationId {
                radioReservationManager.updateStatus(id: resId, status: .failed, errorMessage: error.localizedDescription)
                radioReservations = radioReservationManager.items
            }
        }
    }

    public func stopHeadlessRadioRecording(id: UUID) {
        guard let session = headlessRadioSessions.removeValue(forKey: id) else { return }
        let info = session.currentInfo()
        let url = session.stop()
        headlessRadioRecordings.removeAll { $0.id == id }

        if let url {
            lastRecordedURL = url
        }
        if let resId = info.reservationId {
            radioReservationManager.updateStatus(
                id: resId,
                status: url != nil ? .completed : .failed,
                savedFilePath: url?.path,
                errorMessage: url == nil ? (info.errorMessage ?? "ファイルが生成されませんでした") : nil
            )
            radioReservations = radioReservationManager.items
        }

        if let url {
            statusMessage = "ラジオ裏録音完了: \(url.lastPathComponent)"
        } else {
            statusMessage = "ラジオ裏録音停止"
        }
        updateSleepAssertion()
    }

    // MARK: - Channels & Scan

    public func upsertChannel(_ entry: ChannelEntry) {
        if let idx = channels.firstIndex(where: { $0.uhfChannel == entry.uhfChannel }) {
            var merged = channels[idx]
            if !entry.stationName.isEmpty { merged.stationName = entry.stationName }
            if !entry.lastProgramTitle.isEmpty { merged.lastProgramTitle = entry.lastProgramTitle }
            merged.signalSnrDb = max(merged.signalSnrDb, entry.signalSnrDb)
            channels[idx] = merged
        } else {
            channels.append(entry)
            channels.sort { $0.uhfChannel < $1.uhfChannel }
        }
        ChannelStore.save(channels)
    }

    public func removeChannel(_ uhfCh: Int) {
        channels.removeAll { $0.uhfChannel == uhfCh }
        ChannelStore.save(channels)
    }

    public func startScan(startCh: Int = 13, endCh: Int = 52) {
        stopRadio()
        stopReceiving()
        guard ensureDeviceOpen() else { return }

        if currentDirectSamplingMode != 0 {
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            currentDirectSamplingMode = 0
        }
        bridge.useRadioMode = false
        scanProgress = ScanProgress()
        scanProgress.isScanning = true
        scanProgress.startChannel = startCh
        scanProgress.endChannel = endCh
        scanProgress.currentChannel = startCh
        scanProgress.statusText = "スキャン開始..."

        startRtlAsyncIfNeeded()

        scanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var found: [ChannelEntry] = []

            for ch in startCh...endCh {
                if Task.isCancelled { break }
                self.scanProgress.currentChannel = ch
                self.scanProgress.statusText = "UHF \(ch)ch (\(String(format: "%.2f", Double(rtlsdr_src_uhf_channel_freq_hz(Int32(ch))) / 1e6)) MHz) スキャン中..."

                self.tsParser.reset()
                isdbt_demod_reset(self.demod)
                rtlsdr_src_tune_channel(self.sdrSource, Int32(ch))

                var lockedOfdm = false
                var lockedTs = false
                var bestSnr: Float = 0

                for _ in 0..<5 {
                    try? await Task.sleep(nanoseconds: 110_000_000)
                    if Task.isCancelled { break }
                    var st = IsdbtStatus()
                    isdbt_demod_get_status(self.demod, &st)
                    self.telemetry = DemodTelemetry(from: st)
                    if st.ofdm_locked {
                        lockedOfdm = true
                        bestSnr = max(bestSnr, st.snr_db)
                        break
                    }
                }

                if lockedOfdm && !Task.isCancelled {
                    self.scanProgress.statusText = "UHF \(ch)ch OFDMロック! 放送局情報を取得中..."
                    for _ in 0..<22 {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        if Task.isCancelled { break }
                        var st = IsdbtStatus()
                        isdbt_demod_get_status(self.demod, &st)
                        self.telemetry = DemodTelemetry(from: st)
                        bestSnr = max(bestSnr, st.snr_db)
                        if st.ts_locked { lockedTs = true }
                        if !self.tsParser.snapshot.serviceName.isEmpty {
                            break
                        }
                    }
                }

                if (lockedOfdm && (self.telemetry.tmccLocked || self.telemetry.tsLocked || bestSnr > 2.0)) || lockedTs {
                    let entry = ChannelEntry(
                        uhfChannel: ch,
                        stationName: self.tsParser.snapshot.serviceName,
                        lastProgramTitle: self.tsParser.snapshot.presentProgram?.title ?? "",
                        signalSnrDb: bestSnr
                    )
                    found.append(entry)
                    self.scanProgress.foundChannels = found
                    self.upsertChannel(entry)
                }
            }

            rtlsdr_src_stop(self.sdrSource)
            self.scanProgress.isScanning = false
            self.scanProgress.statusText = "スキャン完了: \(found.count) 局見つかりました"
            self.statusMessage = self.scanProgress.statusText
            self.telemetry = DemodTelemetry()
        }
    }

    public func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        if scanProgress.isScanning {
            rtlsdr_src_stop(sdrSource)
            scanProgress.isScanning = false
            scanProgress.statusText = "スキャン中止"
        }
    }

    // MARK: - EPG Multi-Channel Refresh

    public func refreshAllEpg() {
        guard !channels.isEmpty, !epgRefreshProgress.isRefreshing else { return }
        if recordingState.isRecording {
            statusMessage = "録画中は全局 EPG 更新を実行できません"
            return
        }
        let restoreChannel = currentChannel
        let wasReceiving = isReceiving
        let targetChannels = channels.map { $0.uhfChannel }

        stopRadio()
        stopReceiving()
        guard ensureDeviceOpen() else { return }

        if currentDirectSamplingMode != 0 {
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            currentDirectSamplingMode = 0
        }
        bridge.useRadioMode = false
        epgRefreshProgress = EpgRefreshProgress(
            isRefreshing: true,
            completed: 0,
            total: targetChannels.count,
            currentChannel: targetChannels[0],
            statusText: "EPG を取得中..."
        )
        startRtlAsyncIfNeeded()

        epgTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for (idx, ch) in targetChannels.enumerated() {
                if Task.isCancelled { break }
                self.epgRefreshProgress.completed = idx
                self.epgRefreshProgress.currentChannel = ch
                self.epgRefreshProgress.statusText = "ch\(ch) の番組表を取得中 (\(idx + 1)/\(targetChannels.count))..."
                self.tsParser.reset()
                isdbt_demod_reset(self.demod)
                rtlsdr_src_tune_channel(self.sdrSource, Int32(ch))
                try? await Task.sleep(nanoseconds: 50_000_000)
                isdbt_demod_reset(self.demod)

                // Dwell ~3.5s per station to gather L-EIT 0x4E + 0x50 schedule
                for _ in 0..<18 {
                    if Task.isCancelled { break }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    let snap = self.tsParser.snapshot
                    var progs = snap.schedulePrograms
                    if let p = snap.presentProgram { progs.append(p) }
                    if let f = snap.followingProgram { progs.append(f) }
                    if self.epgStore.merge(channel: ch, programs: progs) {
                        self.epgByChannel = self.epgStore.byChannel
                    }
                }
            }
            rtlsdr_src_stop(self.sdrSource)
            self.epgRefreshProgress.completed = targetChannels.count
            self.epgRefreshProgress.isRefreshing = false
            self.epgRefreshProgress.statusText = "EPG 更新完了"

            if wasReceiving, let restoreChannel {
                self.tune(channel: restoreChannel)
            }
        }
    }

    public func cancelEpgRefresh() {
        epgTask?.cancel()
        epgTask = nil
        if epgRefreshProgress.isRefreshing {
            rtlsdr_src_stop(sdrSource)
            epgRefreshProgress.isRefreshing = false
            epgRefreshProgress.statusText = "EPG 更新を中止しました"
        }
    }

    // MARK: - Recording Reservations

    public func addReservation(
        channel: Int,
        stationName: String,
        programTitle: String,
        eventId: UInt16 = 0,
        startTime: Date,
        endTime: Date,
        format: RecordingFormat? = nil,
        isHeadless: Bool? = nil
    ) {
        let r = RecordingReservation(
            uhfChannel: channel,
            stationName: stationName,
            programTitle: programTitle,
            eventId: eventId,
            startTime: startTime,
            endTime: endTime,
            format: format ?? settings.recordingFormat,
            isHeadless: isHeadless ?? settings.headlessReservationDefault
        )
        reservationManager.add(r)
        reservations = reservationManager.items
        updateSleepAssertion()
    }

    public func toggleReservation(channel: Int, stationName: String, program: ProgramInfo) {
        if let existing = reservationManager.matchingReservation(channel: channel, eventId: program.eventId, startTime: program.startTime) {
            removeReservation(id: existing.id)
        } else if let start = program.startTime {
            let end = start.addingTimeInterval(TimeInterval(max(60, program.durationSeconds)))
            addReservation(
                channel: channel,
                stationName: stationName,
                programTitle: program.title,
                eventId: program.eventId,
                startTime: start,
                endTime: end
            )
        }
    }

    public func isProgramReserved(channel: Int, program: ProgramInfo) -> Bool {
        reservationManager.isReserved(channel: channel, eventId: program.eventId, startTime: program.startTime)
    }

    public func removeReservation(id: UUID) {
        if activeReservationId == id && recordingState.isRecording {
            stopRecording()
        }
        if let headless = headlessSessions.values.first(where: { $0.currentInfo().reservationId == id }) {
            stopHeadlessRecording(id: headless.id)
        }
        reservationManager.remove(id: id)
        reservations = reservationManager.items
        updateSleepAssertion()
    }

    // MARK: - Radio Recording Reservations

    public func addRadioReservation(
        freqHz: UInt32,
        band: RadioBand,
        mode: RadioMode,
        stationName: String,
        programTitle: String,
        startTime: Date,
        endTime: Date,
        format: RadioAudioFormat? = nil,
        isHeadless: Bool? = nil
    ) {
        let r = RadioReservation(
            freqHz: freqHz,
            band: band,
            mode: mode,
            stationName: stationName,
            programTitle: programTitle,
            startTime: startTime,
            endTime: endTime,
            format: format ?? settings.radioRecordingFormat,
            isHeadless: isHeadless ?? settings.headlessReservationDefault
        )
        radioReservationManager.add(r)
        radioReservations = radioReservationManager.items
        updateSleepAssertion()
    }

    public func toggleRadioReservation(preset: RadioStationPreset, program: RadioProgramItem) {
        if let existing = radioReservationManager.matchingReservation(freqHz: preset.freqHz, startTime: program.startTime) {
            removeRadioReservation(id: existing.id)
        } else {
            let end = max(program.startTime.addingTimeInterval(60), program.endTime)
            addRadioReservation(
                freqHz: preset.freqHz,
                band: preset.band,
                mode: preset.mode,
                stationName: preset.name,
                programTitle: program.title,
                startTime: program.startTime,
                endTime: end
            )
        }
    }

    public func isRadioProgramReserved(freqHz: UInt32, startTime: Date) -> Bool {
        radioReservationManager.isReserved(freqHz: freqHz, startTime: startTime)
    }

    public func removeRadioReservation(id: UUID) {
        if activeRadioReservationId == id && radioIsRecording {
            stopRadioRecording()
        }
        if let headless = headlessRadioSessions.values.first(where: { $0.currentInfo().reservationId == id }) {
            stopHeadlessRadioRecording(id: headless.id)
        }
        radioReservationManager.remove(id: id)
        radioReservations = radioReservationManager.items
        updateSleepAssertion()
    }

    private func startReservationTimer() {
        reservationTimer?.invalidate()
        reservationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.processReservationTick()
            }
        }
    }

    private func processReservationTick() {
        let now = Date()
        var changed = false

        for r in reservationManager.items {
            switch r.status {
            case .scheduled:
                let untilStart = r.startTime.timeIntervalSince(now)
                if untilStart <= 15 && now < r.endTime {
                    let hasFreeDongle = resolveDeviceIndex(
                        preferredKey: settings.backgroundDeviceKey,
                        preferBlogV4: false,
                        excluding: busyDeviceIndices(excludingMain: false)
                    ) != nil

                    if hasFreeDongle {
                        startHeadlessRecording(
                            channel: r.uhfChannel,
                            stationName: r.stationName,
                            programTitle: r.programTitle,
                            format: r.format,
                            reservationId: r.id
                        )
                        changed = true
                    } else if r.isHeadless || settings.headlessReservationDefault {
                        if currentChannel == r.uhfChannel && isReceiving && telemetry.tsLocked && !recordingState.isRecording {
                            activeReservationId = r.id
                            startRecording(formatOverride: r.format, titleOverride: r.programTitle)
                            reservationManager.updateStatus(id: r.id, status: .recording)
                            changed = true
                        } else {
                            startHeadlessRecording(
                                channel: r.uhfChannel,
                                stationName: r.stationName,
                                programTitle: r.programTitle,
                                format: r.format,
                                reservationId: r.id
                            )
                            changed = true
                        }
                    } else {
                        // Foreground reservation
                        if currentChannel != r.uhfChannel || !isReceiving {
                            tune(channel: r.uhfChannel)
                        }
                        reservationManager.updateStatus(id: r.id, status: .preTuning)
                        changed = true
                    }
                } else if now >= r.endTime {
                    reservationManager.updateStatus(id: r.id, status: .failed, errorMessage: "開始時刻を過ぎました")
                    changed = true
                }
            case .preTuning:
                if now >= r.endTime {
                    reservationManager.updateStatus(id: r.id, status: .failed, errorMessage: "信号ロックできませんでした")
                    changed = true
                } else if now >= r.startTime && telemetry.tsLocked && !recordingState.isRecording {
                    activeReservationId = r.id
                    startRecording(formatOverride: r.format, titleOverride: r.programTitle)
                    reservationManager.updateStatus(id: r.id, status: .recording)
                    changed = true
                }
            case .recording:
                if now >= r.endTime {
                    if let headless = headlessSessions.values.first(where: { $0.currentInfo().reservationId == r.id }) {
                        stopHeadlessRecording(id: headless.id)
                        changed = true
                    } else if activeReservationId == r.id {
                        stopRecording()
                        changed = true
                    }
                }
            default:
                break
            }
        }

        if changed {
            reservations = reservationManager.items
            updateSleepAssertion()
        }

        // Radio reservations
        var radioChanged = false
        for r in radioReservationManager.items {
            switch r.status {
            case .scheduled:
                let untilStart = r.startTime.timeIntervalSince(now)
                if untilStart <= 10 && now < r.endTime {
                    let preferredKey = settings.backgroundDeviceKey.isEmpty ? settings.radioDeviceKey : settings.backgroundDeviceKey
                    let hasFreeDongle = resolveDeviceIndex(
                        preferredKey: preferredKey,
                        preferBlogV4: true,
                        excluding: busyDeviceIndices(excludingMain: false)
                    ) != nil

                    if hasFreeDongle {
                        startHeadlessRadioRecording(
                            freqHz: r.freqHz,
                            band: r.band,
                            mode: r.mode,
                            stationName: r.stationName,
                            programTitle: r.programTitle,
                            format: r.format,
                            reservationId: r.id
                        )
                        radioChanged = true
                    } else if r.isHeadless || settings.headlessReservationDefault {
                        if radioIsPlaying && radioFrequencyHz == r.freqHz && radioMode == r.mode && !radioIsRecording {
                            activeRadioReservationId = r.id
                            startRadioRecording(formatOverride: r.format, titleOverride: r.programTitle)
                            radioReservationManager.updateStatus(id: r.id, status: .recording)
                        } else {
                            startHeadlessRadioRecording(
                                freqHz: r.freqHz,
                                band: r.band,
                                mode: r.mode,
                                stationName: r.stationName,
                                programTitle: r.programTitle,
                                format: r.format,
                                reservationId: r.id
                            )
                        }
                        radioChanged = true
                    } else {
                        // Foreground radio reservation
                        if !radioIsPlaying || radioFrequencyHz != r.freqHz || radioMode != r.mode {
                            tuneRadio(freqHz: r.freqHz, mode: r.mode, band: r.band, stationName: r.stationName)
                        }
                        if now >= r.startTime && radioIsPlaying && !radioIsRecording {
                            activeRadioReservationId = r.id
                            startRadioRecording(formatOverride: r.format, titleOverride: r.programTitle)
                            radioReservationManager.updateStatus(id: r.id, status: .recording)
                        } else {
                            radioReservationManager.updateStatus(id: r.id, status: .preTuning)
                        }
                        radioChanged = true
                    }
                } else if now >= r.endTime {
                    radioReservationManager.updateStatus(id: r.id, status: .failed, errorMessage: "開始時刻を過ぎました")
                    radioChanged = true
                }
            case .preTuning:
                if now >= r.endTime {
                    radioReservationManager.updateStatus(id: r.id, status: .failed, errorMessage: "録音を開始できませんでした")
                    radioChanged = true
                } else if now >= r.startTime && radioIsPlaying && !radioIsRecording {
                    activeRadioReservationId = r.id
                    startRadioRecording(formatOverride: r.format, titleOverride: r.programTitle)
                    radioReservationManager.updateStatus(id: r.id, status: .recording)
                    radioChanged = true
                }
            case .recording:
                if now >= r.endTime {
                    if let headless = headlessRadioSessions.values.first(where: { $0.currentInfo().reservationId == r.id }) {
                        stopHeadlessRadioRecording(id: headless.id)
                        radioChanged = true
                    } else if activeRadioReservationId == r.id {
                        stopRadioRecording()
                        radioChanged = true
                    }
                }
            default:
                break
            }
        }

        if radioChanged {
            radioReservations = radioReservationManager.items
            updateSleepAssertion()
        }
    }

    private func updateSleepAssertion() {
        let now = Date()
        let needsAwake = recordingState.isRecording
            || radioIsRecording
            || !headlessRecordings.isEmpty
            || !headlessRadioRecordings.isEmpty
            || reservations.contains { r in
                (r.status == .scheduled || r.status == .preTuning || r.status == .recording) &&
                r.startTime.timeIntervalSince(now) < 120
            }
            || radioReservations.contains { r in
                (r.status == .scheduled || r.status == .preTuning || r.status == .recording) &&
                r.startTime.timeIntervalSince(now) < 120
            }
        if needsAwake && sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated],
                reason: "SDR-Master 録画・予約待機中"
            )
        } else if !needsAwake, let act = sleepActivity {
            ProcessInfo.processInfo.endActivity(act)
            sleepActivity = nil
        }
    }

    // MARK: - SDR Radio Mode

    private func currentRadioIfHz() -> Double {
        let loOffset = settings.radioUpconverterOffsetHz
        return (radioFrequencyHz < 1_000_000 && loOffset == 0) ? -250_000.0 : 250_000.0
    }

    private func configureRadioDemod(ifHz: Double = 250_000.0) {
        let bw: Float = (radioMode == .wfm) ? 110000.0 : (radioMode == .nfm ? 12500.0 : radioBandwidthHz)
        radio_demod_configure(
            radioDemod,
            2048000.0,
            ifHz,
            RadioModulation(rawValue: UInt32(radioMode.rawValue)),
            settings.radioStereoEnabled,
            bw
        )
    }

    public func tuneRadio(freqHz: UInt32, mode: RadioMode? = nil, band: RadioBand? = nil, stationName: String = "") {
        if let b = band { radioBand = b }
        if let m = mode { radioMode = m }
        radioFrequencyHz = freqHz
        radioCurrentStationName = stationName

        if appMode != .radio {
            stopReceiving()
            appMode = .radio
        }
        guard ensureDeviceOpen(forMode: .radio) else { return }

        syncMediaCallbacks()
        bridge.useRadioMode = true
        let loOffset = settings.radioUpconverterOffsetHz
        let ifHz: Double = (freqHz < 1_000_000 && loOffset == 0) ? -250_000.0 : 250_000.0
        configureRadioDemod(ifHz: ifHz)

        // NEVER enable direct sampling on RTL-SDR Blog V4 (internal HF upconverter is handled by librtlsdr!)
        let needsDirect = !activeDeviceIsBlogV4 && (freqHz < 22_000_000) && (loOffset == 0)
        let desiredDirect = needsDirect ? settings.radioDirectSamplingMode : 0
        if desiredDirect != currentDirectSamplingMode {
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(desiredDirect))
            currentDirectSamplingMode = desiredDirect
        }

        // Shift RF center so target sits at +250 kHz IF (or -250 kHz IF below 1 MHz to stay above Blog V4's 500 kHz floor).
        let rawTune = Int64(freqHz) + Int64(loOffset) - Int64(ifHz)
        let targetTuneHz = UInt32(max(100_000, rawTune))
        let rc = rtlsdr_src_tune_freq(sdrSource, targetTuneHz)
        guard rc == 0 else {
            statusMessage = "ラジオ選局失敗 (code \(rc))"
            return
        }

        startRtlAsyncIfNeeded()
        radioIsPlaying = true
        let fLabel = radioBand == .am ? "\(freqHz / 1000) kHz" : String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
        statusMessage = "ラジオ受信中: \(stationName.isEmpty ? fLabel : stationName)"
        startRadioTimer()
    }

    public func stopRadio() {
        if radioIsRecording {
            stopRadioRecording()
        }
        radioTimer?.invalidate()
        radioTimer = nil
        if !isReceiving && !scanProgress.isScanning && !epgRefreshProgress.isRefreshing {
            closeMainDevice()
        }
        radioIsPlaying = false
        radioStatus = RadioTelemetry()
        radioSpectrum = Array(repeating: -90, count: 256)
        radioWfPixels = []
        radioWaterfallImage = nil
        radioWfTickCount = 0
        statusMessage = "ラジオ停止"
    }

    public func clearRadioWaterfall() {
        radioWfPixels = []
        radioWaterfallImage = nil
        radio_demod_clear_spectrum(radioDemod)
    }

    private func wireLocationCallbacks() {
        locationManager.onUpdate = { [weak self] lat, lon in
            guard let self else { return }
            self.isLocatingStation = false
            let grid = MaidenheadGrid.fromCoordinate(lat: lat, lon: lon, precision: 6)
            var updated = self.settings
            updated.stationLatitude = lat
            updated.stationLongitude = lon
            updated.stationGridLocator = grid
            updated.hasStationLocation = true
            updated.stationLocationManual = false
            self.applySettings(updated)
            self.locationStatus = String(format: "現在地を取得しました: %@ (%.4f°, %.4f°)", grid, lat, lon)
        }
        locationManager.onError = { [weak self] msg in
            guard let self else { return }
            self.isLocatingStation = false
            self.locationStatus = msg
        }
    }

    public func requestStationLocation(userInitiated: Bool = true) {
        isLocatingStation = true
        locationStatus = "現在地を取得中..."
        locationManager.requestOnce(userInitiated: userInitiated)
    }

    @discardableResult
    public func applyStationGridLocator(_ raw: String) -> Bool {
        guard let parsed = MaidenheadGrid.toCoordinate(raw) else {
            locationStatus = "グリッドロケータの形式が不正です（例: PM95vq / PM95 / PM95vq52）"
            return false
        }
        var updated = settings
        updated.stationLatitude = parsed.lat
        updated.stationLongitude = parsed.lon
        updated.stationGridLocator = parsed.normalized
        updated.hasStationLocation = true
        updated.stationLocationManual = true
        applySettings(updated)
        locationStatus = String(format: "手動設定: %@ (%.4f°, %.4f°)", parsed.normalized, parsed.lat, parsed.lon)
        return true
    }

    public func locateStationOnLaunchIfEnabled() {
        if settings.stationAutoLocateOnLaunch && !settings.stationLocationManual {
            requestStationLocation(userInitiated: false)
        }
    }

    public func toggleRadioRecording() {
        if radioIsRecording {
            stopRadioRecording()
        } else {
            startRadioRecording()
        }
    }

    public func startRadioRecording(formatOverride: RadioAudioFormat? = nil, titleOverride: String? = nil) {
        guard radioIsPlaying else { return }
        let fmt = formatOverride ?? settings.radioRecordingFormat
        let name = RadioRecorder.makeFilename(
            stationName: radioCurrentStationName,
            freqHz: radioFrequencyHz,
            format: fmt,
            programTitle: titleOverride ?? ""
        )
        let dir = settings.recordingDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        do {
            try radioRecorder.start(outputURL: url, format: fmt)
            radioRecordStopAt = (activeRadioReservationId == nil && radioRecordAutoStopMinutes > 0)
                ? Date().addingTimeInterval(TimeInterval(radioRecordAutoStopMinutes * 60))
                : nil
            statusMessage = "ラジオ録音中: \(url.lastPathComponent)"
        } catch {
            radioRecordStopAt = nil
            statusMessage = "ラジオ録音エラー: \(error.localizedDescription)"
            if let resId = activeRadioReservationId {
                radioReservationManager.updateStatus(id: resId, status: .failed, errorMessage: error.localizedDescription)
                radioReservations = radioReservationManager.items
                activeRadioReservationId = nil
            }
        }
    }

    public func stopRadioRecording() {
        radioRecordStopAt = nil
        let url = radioRecorder.stop()
        if let url {
            lastRecordedURL = url
            statusMessage = "ラジオ録音完了: \(url.lastPathComponent)"
        }
        if let resId = activeRadioReservationId {
            radioReservationManager.updateStatus(
                id: resId,
                status: url != nil ? .completed : .failed,
                savedFilePath: url?.path,
                errorMessage: url == nil ? "ファイルが生成されませんでした" : nil
            )
            radioReservations = radioReservationManager.items
            activeRadioReservationId = nil
        }
        updateSleepAssertion()
    }

    public func updateRadioAutoStopMinutes(_ minutes: Int) {
        let clamped = max(0, minutes)
        radioRecordAutoStopMinutes = clamped
        if radioIsRecording {
            radioRecordStopAt = clamped > 0
                ? Date().addingTimeInterval(TimeInterval(clamped * 60))
                : nil
        }
    }

    public func addRadioBookmark(name: String) {
        let label = name.trimmingCharacters(in: .whitespaces).isEmpty
            ? (radioBand == .am ? "\(radioFrequencyHz / 1000) kHz" : String(format: "%.3f MHz", Double(radioFrequencyHz) / 1_000_000.0))
            : name
        let preset = RadioStationPreset(name: label, freqHz: radioFrequencyHz, band: radioBand, mode: radioMode, isBuiltIn: false)
        radioPresets.insert(preset, at: 0)
        RadioPresetStore.save(radioPresets)
    }

    public func removeRadioPreset(id: UUID) {
        radioPresets.removeAll { $0.id == id }
        RadioPresetStore.save(radioPresets)
    }

    public func startRadioScan(
        band: RadioBand,
        startHz: UInt32,
        endHz: UInt32,
        stepHz: UInt32,
        snrThresholdDb: Float = 8.0
    ) {
        cancelRadioScan()
        stopRadio()
        stopReceiving()
        guard ensureDeviceOpen(forMode: .radio) else { return }

        bridge.useRadioMode = true
        bridge.muteRadioAudio = true
        let mode = band.defaultMode
        let loOffset = settings.radioUpconverterOffsetHz
        let bw: Float = (mode == .wfm) ? 110000.0 : (band == .am ? 6000.0 : 5000.0)
        radio_demod_set_squelch(radioDemod, -120.0)

        var progress = RadioScanProgress()
        progress.isScanning = true
        progress.band = band
        progress.startFreqHz = min(startHz, endHz)
        progress.endFreqHz = max(startHz, endHz)
        progress.currentFreqHz = progress.startFreqHz
        progress.statusText = "\(band.displayName) スキャン開始..."
        radioScanProgress = progress

        startRtlAsyncIfNeeded()

        radioScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var rawHits: [RadioScanHit] = []
            var f = progress.startFreqHz
            let step = max(1000, stepHz)

            while f <= progress.endFreqHz && !Task.isCancelled {
                let ifHz: Double = (f < 1_000_000 && loOffset == 0) ? -250_000.0 : 250_000.0
                radio_demod_configure(self.radioDemod, 2048000.0, ifHz, RadioModulation(rawValue: UInt32(mode.rawValue)), self.settings.radioStereoEnabled, bw)
                let needsDirect = !self.activeDeviceIsBlogV4 && (f < 22_000_000) && (loOffset == 0)
                let desiredDirect = needsDirect ? self.settings.radioDirectSamplingMode : 0
                if desiredDirect != self.currentDirectSamplingMode {
                    rtlsdr_src_set_direct_sampling(self.sdrSource, Int32(desiredDirect))
                    self.currentDirectSamplingMode = desiredDirect
                }
                let tuneHz = UInt32(max(100_000, Int64(f) + Int64(loOffset) - Int64(ifHz)))
                rtlsdr_src_tune_freq(self.sdrSource, tuneHz)

                self.radioScanProgress.currentFreqHz = f
                let fLabel = (band == .am) ? "\(f / 1000) kHz" : String(format: "%.3f MHz", Double(f) / 1_000_000.0)
                self.radioScanProgress.statusText = "\(fLabel) 探索中..."

                try? await Task.sleep(nanoseconds: 120_000_000)
                if Task.isCancelled { break }

                var st = RadioStatus()
                radio_demod_get_status(self.radioDemod, &st)
                if st.snr_db >= snrThresholdDb {
                    let hit = RadioScanHit(
                        freqHz: f,
                        band: band,
                        mode: mode,
                        stationName: self.lookupRadioStationName(freqHz: f, band: band),
                        signalDbfs: st.channel_dbfs,
                        snrDb: st.snr_db,
                        stereoLocked: st.stereo_locked
                    )
                    if let last = rawHits.last, (Int64(f) - Int64(last.freqHz)) <= Int64(step * 2) {
                        if hit.snrDb > last.snrDb {
                            rawHits[rawHits.count - 1] = hit
                        }
                    } else {
                        rawHits.append(hit)
                    }
                    self.radioScanProgress.foundStations = rawHits
                }

                let next = UInt64(f) + UInt64(step)
                if next > UInt64(UInt32.max) { break }
                f = UInt32(next)
            }

            self.bridge.muteRadioAudio = false
            self.radioScanProgress.isScanning = false
            self.radioScanProgress.foundStations = rawHits
            self.radioScanProgress.statusText = Task.isCancelled
                ? "スキャン中止 (\(rawHits.count) 局検出)"
                : "スキャン完了: \(rawHits.count) 局見つかりました"
            self.statusMessage = self.radioScanProgress.statusText
            if !self.radioIsPlaying && !self.isReceiving {
                self.closeMainDevice()
            }
        }
    }

    public func cancelRadioScan() {
        radioScanTask?.cancel()
        radioScanTask = nil
        bridge.muteRadioAudio = false
        if radioScanProgress.isScanning {
            radioScanProgress.isScanning = false
            radioScanProgress.statusText = "スキャン中止"
            if !radioIsPlaying && !isReceiving {
                closeMainDevice()
            }
        }
    }

    public func addScannedRadioPresets(_ hits: [RadioScanHit]) {
        var added = 0
        for hit in hits {
            let exists = radioPresets.contains { $0.band == hit.band && abs(Int64($0.freqHz) - Int64(hit.freqHz)) < (hit.band == .fm ? 25_000 : 2_000) }
            if !exists {
                let preset = RadioStationPreset(
                    name: hit.stationName,
                    freqHz: hit.freqHz,
                    band: hit.band,
                    mode: hit.mode,
                    isBuiltIn: false
                )
                radioPresets.insert(preset, at: 0)
                added += 1
            }
        }
        if added > 0 {
            RadioPresetStore.save(radioPresets)
            statusMessage = "スキャン結果から \(added) 局をプリセット登録しました"
        }
    }

    private func lookupRadioStationName(freqHz: UInt32, band: RadioBand) -> String {
        let tol: Int64 = (band == .fm) ? 25_000 : 2_000
        if let matched = RadioStationPreset.builtInPresets.first(where: { $0.band == band && abs(Int64($0.freqHz) - Int64(freqHz)) <= tol }) {
            return matched.name
        }
        return band == .am
            ? "AM \(freqHz / 1000) kHz"
            : String(format: "%@ %.3f MHz", band == .fm ? "FM" : "SW", Double(freqHz) / 1_000_000.0)
    }

    // MARK: - Opt-in radiko XML Radio Program Guide

    public func setRadioProgramXmlEnabled(_ enabled: Bool) {
        var s = settings
        s.radioProgramXmlEnabled = enabled
        applySettings(s)
    }

    public func setRadioProgramAreaId(_ areaId: String) {
        var s = settings
        s.radioProgramAreaId = areaId
        applySettings(s)
    }

    public func refreshRadioProgramXml(force: Bool = false) {
        guard settings.radioProgramXmlEnabled else { return }
        if !force, radioXmlLoading { return }
        radioXmlTask?.cancel()
        radioXmlLoading = true
        radioXmlError = nil
        let areaId = settings.radioProgramAreaId

        radioXmlTask = Task { [weak self] in
            do {
                let result = try await RadikoProgramService.fetchTodayPrograms(areaId: areaId)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.settings.radioProgramXmlEnabled else { return }
                    self.radioResolvedAreaId = result.resolvedAreaId
                    self.radioGuidesByStationId = result.guides
                    self.radioXmlLastUpdated = Date()
                    self.radioXmlError = nil
                    self.radioXmlLoading = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.radioXmlError = error.localizedDescription
                    self.radioXmlLoading = false
                }
            }
        }
    }

    public func radioGuide(for preset: RadioStationPreset) -> RadioStationGuide? {
        guard !radioGuidesByStationId.isEmpty else { return nil }
        if let sid = preset.radikoStationId, let guide = radioGuidesByStationId[sid] {
            return guide
        }
        if let sid = RadikoProgramService.resolveStationId(
            freqHz: preset.freqHz,
            band: preset.band,
            stationName: preset.name,
            presets: radioPresets,
            guides: radioGuidesByStationId
        ) {
            return radioGuidesByStationId[sid]
        }
        return nil
    }

    public func currentRadioGuide() -> RadioStationGuide? {
        guard !radioGuidesByStationId.isEmpty else { return nil }
        if let sid = RadikoProgramService.resolveStationId(
            freqHz: radioFrequencyHz,
            band: radioBand,
            stationName: radioCurrentStationName,
            presets: radioPresets,
            guides: radioGuidesByStationId
        ) {
            return radioGuidesByStationId[sid]
        }
        return nil
    }

    private func startRadioXmlTimer() {
        radioXmlTimer?.invalidate()
        radioXmlTimer = Timer.scheduledTimer(withTimeInterval: 900.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.settings.radioProgramXmlEnabled else { return }
                self.refreshRadioProgramXml()
            }
        }
    }

    // MARK: - Timers

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var st = IsdbtStatus()
                isdbt_demod_get_status(self.demod, &st)
                self.telemetry = DemodTelemetry(from: st)

                var mpSt = MediaPlayerStats()
                media_player_get_stats(self.player, &mpSt)
                self.outputFps = mpSt.output_fps
                if mpSt.video_width > 0 && mpSt.video_height > 0 {
                    let newSize = CGSize(width: Int(mpSt.video_width), height: Int(mpSt.video_height))
                    if self.videoSize != newSize {
                        self.videoSize = newSize
                    }
                }

                if let ch = self.currentChannel {
                    if st.ts_locked {
                        let name = self.metadata.serviceName.isEmpty ? "UHF \(ch)ch" : self.metadata.serviceName
                        self.statusMessage = "\(name) 受信中 (SNR \(String(format: "%.1f", st.snr_db)) dB)"
                    } else if st.tmcc_locked {
                        self.statusMessage = "UHF \(ch)ch TMCC同期完了・TS同期中..."
                    } else if st.ofdm_locked {
                        self.statusMessage = "UHF \(ch)ch OFDM同期完了・TMCC解析中..."
                    } else {
                        self.statusMessage = "UHF \(ch)ch 信号探索中 (レベル \(String(format: "%.1f", st.signal_level_dbfs)) dBFS)"
                    }
                }
            }
        }
    }

    private func startRadioTimer() {
        radioTimer?.invalidate()
        radioTimer = Timer.scheduledTimer(withTimeInterval: 0.066, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.radioIsPlaying else { return }
                var st = RadioStatus()
                radio_demod_get_status(self.radioDemod, &st)
                self.radioStatus = RadioTelemetry(
                    stereoLocked: st.stereo_locked,
                    signalDbfs: st.signal_dbfs,
                    snrDb: st.snr_db,
                    pilotLevel: st.pilot_level,
                    audioPeak: st.audio_peak
                )
                if self.radioDisplayMode != .off {
                    var bins = [Float](repeating: -90, count: 256)
                    radio_demod_get_spectrum(self.radioDemod, &bins, 256)
                    self.radioSpectrum = bins
                    if self.radioDisplayMode.showsWaterfall {
                        self.radioWfTickCount += 1
                        if self.radioWfTickCount >= 3 { // ~5 Hz waterfall scroll
                            self.radioWfTickCount = 0
                            self.pushRadioWaterfallRow(bins)
                        }
                    }
                }
                if self.radioIsRecording {
                    self.radioRecordingBytes = self.radioRecorder.bytesWritten
                    if let stopAt = self.radioRecordStopAt, Date() >= stopAt {
                        self.stopRadioRecording()
                        self.statusMessage = "タイマーによりラジオ録音を自動停止しました"
                    }
                }
            }
        }
    }

    private func pushRadioWaterfallRow(_ rowDb: [Float]) {
        let rowBytes = radioWfWidth * 3
        if radioWfPixels.count != rowBytes * radioWfHeight {
            radioWfPixels = Array(repeating: 0, count: rowBytes * radioWfHeight)
        }
        radioWfPixels.replaceSubrange(rowBytes..<(rowBytes * radioWfHeight), with: radioWfPixels[0..<(rowBytes * (radioWfHeight - 1))])
        let minDb: Float = -90
        let maxDb: Float = -15
        for x in 0..<radioWfWidth {
            let db = (x < rowDb.count) ? rowDb[x] : minDb
            let t = max(0, min(1, (db - minDb) / (maxDb - minDb)))
            let (r, g, b) = radioWaterfallColor(t)
            radioWfPixels[x * 3] = r
            radioWfPixels[x * 3 + 1] = g
            radioWfPixels[x * 3 + 2] = b
        }
        let data = Data(radioWfPixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return }
        radioWaterfallImage = CGImage(
            width: radioWfWidth,
            height: radioWfHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 24,
            bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func radioWaterfallColor(_ t: Float) -> (UInt8, UInt8, UInt8) {
        let r: Float
        let g: Float
        let b: Float
        if t < 0.35 {
            let u = t / 0.35
            r = 8 + 10 * u
            g = 16 + 48 * u
            b = 36 + 130 * u
        } else if t < 0.70 {
            let u = (t - 0.35) / 0.35
            r = 18 + 210 * u
            g = 64 + 170 * u
            b = 166 - 70 * u
        } else {
            let u = (t - 0.70) / 0.30
            r = 228 + 27 * u
            g = 234 + 21 * u
            b = 96 + 159 * u
        }
        return (
            UInt8(max(0, min(255, r))),
            UInt8(max(0, min(255, g))),
            UInt8(max(0, min(255, b)))
        )
    }
}
