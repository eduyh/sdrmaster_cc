import CIsdbtDemod
import Foundation

public struct HeadlessRecordingInfo: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var uhfChannel: Int
    public var stationName: String
    public var programTitle: String
    public var deviceIndex: Int
    public var deviceLabel: String
    public var format: RecordingFormat
    public var startTime: Date
    public var isLocked: Bool
    public var isRecordingFile: Bool
    public var snrDb: Float
    public var bytesWritten: UInt64
    public var subtitleCount: Int
    public var outputURL: URL?
    public var subtitleURL: URL?
    public var reservationId: UUID?
    public var statusText: String
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        uhfChannel: Int,
        stationName: String = "",
        programTitle: String = "",
        deviceIndex: Int,
        deviceLabel: String = "",
        format: RecordingFormat = .mp4,
        startTime: Date = Date(),
        isLocked: Bool = false,
        isRecordingFile: Bool = false,
        snrDb: Float = 0,
        bytesWritten: UInt64 = 0,
        subtitleCount: Int = 0,
        outputURL: URL? = nil,
        subtitleURL: URL? = nil,
        reservationId: UUID? = nil,
        statusText: String = "選局中...",
        errorMessage: String? = nil
    ) {
        self.id = id
        self.uhfChannel = uhfChannel
        self.stationName = stationName
        self.programTitle = programTitle
        self.deviceIndex = deviceIndex
        self.deviceLabel = deviceLabel
        self.format = format
        self.startTime = startTime
        self.isLocked = isLocked
        self.isRecordingFile = isRecordingFile
        self.snrDb = snrDb
        self.bytesWritten = bytesWritten
        self.subtitleCount = subtitleCount
        self.outputURL = outputURL
        self.subtitleURL = subtitleURL
        self.reservationId = reservationId
        self.statusText = statusText
        self.errorMessage = errorMessage
    }
}

/// Zero-UI / zero-audio / zero-video-decode 1seg recorder session.
/// Can run simultaneously with TV/Radio on a second RTL-SDR dongle, or alone on a single dongle.
public final class HeadlessRecorderSession {
    public let id: UUID
    public let deviceIndex: Int
    public var onUpdate: ((HeadlessRecordingInfo) -> Void)?

    private final class CallbackBox {
        let demod: OpaquePointer
        let tsParser: TransportStreamParser
        let recorder: TsRecorder
        init(demod: OpaquePointer, tsParser: TransportStreamParser, recorder: TsRecorder) {
            self.demod = demod
            self.tsParser = tsParser
            self.recorder = recorder
        }
    }

    private let sdrSource: OpaquePointer
    private let demod: OpaquePointer
    private let tsParser = TransportStreamParser()
    private let captionDecoder = AribCaptionDecoder()
    private let recorder = TsRecorder()
    private let srtWriter = SubtitleSrtWriter()
    private let box: CallbackBox
    private let stateLock = NSLock()

    private var info: HeadlessRecordingInfo
    private var outputDirectory: URL = TsRecorder.defaultDirectory
    private var exportSrt: Bool = true
    private var pollTimer: DispatchSourceTimer?
    private var stopped: Bool = false

    public init(id: UUID = UUID(), deviceIndex: Int, deviceLabel: String, channel: Int, stationName: String, programTitle: String, format: RecordingFormat, reservationId: UUID?) {
        self.id = id
        self.deviceIndex = deviceIndex
        self.sdrSource = rtlsdr_src_create()
        self.demod = isdbt_demod_create()
        self.box = CallbackBox(demod: demod, tsParser: tsParser, recorder: recorder)
        self.info = HeadlessRecordingInfo(
            id: id,
            uhfChannel: channel,
            stationName: stationName,
            programTitle: programTitle,
            deviceIndex: deviceIndex,
            deviceLabel: deviceLabel,
            format: format,
            reservationId: reservationId
        )
    }

    deinit {
        _ = stop()
        isdbt_demod_destroy(demod)
        rtlsdr_src_destroy(sdrSource)
    }

    public func currentInfo() -> HeadlessRecordingInfo {
        stateLock.lock()
        defer { stateLock.unlock() }
        return info
    }

    public func start(
        outputDirectory: URL,
        settings: ReceiverSettings,
        deviceKey: String = ""
    ) throws {
        self.outputDirectory = outputDirectory
        self.exportSrt = settings.exportSubtitleSrt

        let rc = rtlsdr_src_open(sdrSource, Int32(deviceIndex))
        guard rc == 0 else {
            throw NSError(
                domain: "SDRMaster.HeadlessRecorder",
                code: Int(rc),
                userInfo: [NSLocalizedDescriptionKey: "RTL-SDR #\(deviceIndex) を開けませんでした (code \(rc))"]
            )
        }

        let rf = settings.rfProfile(forKey: deviceKey)
        if rf.autoGain {
            rtlsdr_src_set_gain_auto(sdrSource, true)
        } else {
            rtlsdr_src_set_gain_tenth_db(sdrSource, Int32(rf.manualGainTenthDb))
        }
        rtlsdr_src_set_ppm(sdrSource, Int32(rf.ppmCorrection))
        rtlsdr_src_set_direct_sampling(sdrSource, 0)
        if settings.biasTeeEnabled {
            rtlsdr_src_set_bias_tee(sdrSource, true)
        }

        isdbt_demod_reset(demod)
        isdbt_demod_configure_input(demod, 2048000.0, 250000.0)
        isdbt_demod_set_invert_iq(demod, settings.invertIQ)

        let boxPtr = Unmanaged.passUnretained(box).toOpaque()
        isdbt_demod_set_ts_callback(demod, { pktPtr, ud in
            guard let pktPtr, let ud else { return }
            let b = Unmanaged<CallbackBox>.fromOpaque(ud).takeUnretainedValue()
            let buf = UnsafeBufferPointer(start: pktPtr, count: 188)
            b.tsParser.feedPacket(buf)
            b.recorder.feedTsPacket(buf)
        }, boxPtr)

        tsParser.onMetadataUpdated = { [weak self] snap in
            guard let self else { return }
            self.stateLock.lock()
            if !snap.serviceName.isEmpty {
                self.info.stationName = snap.serviceName
            }
            if let title = snap.presentProgram?.title, !title.isEmpty, self.info.programTitle.isEmpty {
                self.info.programTitle = title
            }
            self.stateLock.unlock()
        }

        tsParser.onCaptionPesPacket = { [weak self] pes in
            self?.captionDecoder.feedPesPacket(pes)
        }

        captionDecoder.onCaption = { [weak self] msg in
            guard let self, self.exportSrt, self.srtWriter.isActive else { return }
            self.srtWriter.recordCaption(msg)
            let count = self.srtWriter.cueCount
            self.stateLock.lock()
            self.info.subtitleCount = count
            self.stateLock.unlock()
        }

        recorder.onStateChanged = { [weak self] st in
            guard let self else { return }
            self.stateLock.lock()
            self.info.bytesWritten = st.bytesWritten
            if let err = st.errorMessage {
                self.info.errorMessage = err
            }
            let snapshot = self.info
            self.stateLock.unlock()
            self.onUpdate?(snapshot)
        }

        let ch = currentInfo().uhfChannel
        let tuneRc = rtlsdr_src_tune_channel(sdrSource, Int32(ch))
        guard tuneRc == 0 else {
            rtlsdr_src_close(sdrSource)
            throw NSError(
                domain: "SDRMaster.HeadlessRecorder",
                code: Int(tuneRc),
                userInfo: [NSLocalizedDescriptionKey: "UHF \(ch)ch の選局に失敗しました (code \(tuneRc))"]
            )
        }
        usleep(50_000)
        isdbt_demod_reset(demod)

        rtlsdr_src_start(sdrSource, { buf, len, ud in
            guard let buf, let ud else { return }
            let b = Unmanaged<CallbackBox>.fromOpaque(ud).takeUnretainedValue()
            isdbt_demod_feed_iq_u8(b.demod, buf, len)
        }, boxPtr)

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.4, repeating: 0.4)
        timer.setEventHandler { [weak self] in
            self?.pollTick()
        }
        pollTimer = timer
        timer.resume()

        emitUpdate()
    }

    private func pollTick() {
        var st = IsdbtStatus()
        isdbt_demod_get_status(demod, &st)

        var shouldStartFile = false
        var ch = 13
        var station = ""
        var title = ""
        var fmt: RecordingFormat = .mp4

        stateLock.lock()
        guard !stopped else {
            stateLock.unlock()
            return
        }
        info.isLocked = st.ts_locked
        info.snrDb = st.snr_db
        let elapsed = Date().timeIntervalSince(info.startTime)

        if !info.isRecordingFile {
            if st.ts_locked || (st.ofdm_locked && st.ts_packets > 20 && elapsed >= 4.0) {
                shouldStartFile = true
                info.isRecordingFile = true
                ch = info.uhfChannel
                station = info.stationName
                title = info.programTitle
                fmt = info.format
            } else if st.ofdm_locked {
                info.statusText = String(format: "TS同期中 (SNR %.1f dB)", st.snr_db)
            } else {
                info.statusText = String(format: "信号探索中 (%.1f dBFS)", st.signal_level_dbfs)
            }
        } else {
            info.statusText = String(format: "裏録画中 (SNR %.1f dB)", st.snr_db)
            info.subtitleCount = srtWriter.cueCount
        }
        stateLock.unlock()

        if shouldStartFile {
            let filename = TsRecorder.makeFilename(
                channel: ch,
                stationName: station,
                programTitle: title,
                format: fmt
            )
            let url = outputDirectory.appendingPathComponent(filename)
            do {
                try recorder.start(outputURL: url, format: fmt)
                if exportSrt {
                    srtWriter.start(mediaURL: url)
                }
                stateLock.lock()
                info.outputURL = url
                info.statusText = String(format: "裏録画中 (SNR %.1f dB)", st.snr_db)
                stateLock.unlock()
            } catch {
                stateLock.lock()
                info.isRecordingFile = false
                info.errorMessage = error.localizedDescription
                info.statusText = "録画開始失敗"
                stateLock.unlock()
            }
        }

        emitUpdate()
    }

    private func emitUpdate() {
        stateLock.lock()
        let snap = info
        stateLock.unlock()
        onUpdate?(snap)
    }

    @discardableResult
    public func stop() -> (mediaURL: URL?, subtitleURL: URL?) {
        stateLock.lock()
        if stopped {
            let res = (info.outputURL, info.subtitleURL)
            stateLock.unlock()
            return res
        }
        stopped = true
        stateLock.unlock()

        pollTimer?.cancel()
        pollTimer = nil

        rtlsdr_src_close(sdrSource)
        isdbt_demod_set_ts_callback(demod, nil, nil)
        captionDecoder.reset()

        let mediaURL = recorder.stop()
        let finalCueCount = srtWriter.cueCount
        let srtURL = srtWriter.finish()

        stateLock.lock()
        if let mediaURL { info.outputURL = mediaURL }
        if let srtURL { info.subtitleURL = srtURL }
        info.isRecordingFile = false
        info.subtitleCount = finalCueCount
        info.statusText = "停止"
        stateLock.unlock()

        emitUpdate()
        return (mediaURL, srtURL)
    }
}
