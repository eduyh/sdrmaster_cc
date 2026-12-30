import CIsdbtDemod
import Foundation

public struct HeadlessRadioRecordingInfo: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var deviceIndex: Int
    public var deviceLabel: String
    public var freqHz: UInt32
    public var band: RadioBand
    public var mode: RadioMode
    public var stationName: String
    public var programTitle: String
    public var format: RadioAudioFormat
    public var startTime: Date
    public var bytesWritten: UInt64
    public var signalDbfs: Float
    public var snrDb: Float
    public var outputPath: String?
    public var isRecordingFile: Bool
    public var errorMessage: String?
    public var reservationId: UUID?

    public init(
        id: UUID = UUID(),
        deviceIndex: Int,
        deviceLabel: String = "",
        freqHz: UInt32,
        band: RadioBand,
        mode: RadioMode,
        stationName: String = "",
        programTitle: String = "",
        format: RadioAudioFormat = .m4a,
        startTime: Date = Date(),
        bytesWritten: UInt64 = 0,
        signalDbfs: Float = -90,
        snrDb: Float = 0,
        outputPath: String? = nil,
        isRecordingFile: Bool = false,
        errorMessage: String? = nil,
        reservationId: UUID? = nil
    ) {
        self.id = id
        self.deviceIndex = deviceIndex
        self.deviceLabel = deviceLabel
        self.freqHz = freqHz
        self.band = band
        self.mode = mode
        self.stationName = stationName
        self.programTitle = programTitle
        self.format = format
        self.startTime = startTime
        self.bytesWritten = bytesWritten
        self.signalDbfs = signalDbfs
        self.snrDb = snrDb
        self.outputPath = outputPath
        self.isRecordingFile = isRecordingFile
        self.errorMessage = errorMessage
        self.reservationId = reservationId
    }

    public var frequencyLabel: String {
        band == .am ? "\(freqHz / 1000) kHz" : String(format: "%.3f MHz", Double(freqHz) / 1_000_000.0)
    }
}

/// Independent headless RTL-SDR -> radio_demod -> RadioRecorder session.
/// Runs with zero audio playback so scheduled/background radio recording works silently.
public final class HeadlessRadioRecorderSession {
    public let id = UUID()
    public let deviceIndex: Int
    private let isBlogV4: Bool

    private let sdrSource: OpaquePointer
    private let demod: OpaquePointer
    private let recorder = RadioRecorder()
    private let box: CallbackBox
    private let stateLock = NSLock()
    private var info: HeadlessRadioRecordingInfo
    private var pollTimer: DispatchSourceTimer?
    private var stopped = false

    public var onUpdate: ((HeadlessRadioRecordingInfo) -> Void)?

    private final class CallbackBox {
        let demod: OpaquePointer
        let recorder: RadioRecorder
        init(demod: OpaquePointer, recorder: RadioRecorder) {
            self.demod = demod
            self.recorder = recorder
        }
    }

    public init(
        deviceIndex: Int,
        deviceLabel: String,
        isBlogV4: Bool,
        freqHz: UInt32,
        band: RadioBand,
        mode: RadioMode,
        stationName: String = "",
        programTitle: String = "",
        format: RadioAudioFormat = .m4a,
        reservationId: UUID? = nil
    ) {
        self.deviceIndex = deviceIndex
        self.isBlogV4 = isBlogV4
        self.sdrSource = rtlsdr_src_create()
        self.demod = radio_demod_create()
        self.box = CallbackBox(demod: self.demod, recorder: self.recorder)
        self.info = HeadlessRadioRecordingInfo(
            id: id,
            deviceIndex: deviceIndex,
            deviceLabel: deviceLabel,
            freqHz: freqHz,
            band: band,
            mode: mode,
            stationName: stationName,
            programTitle: programTitle,
            format: format,
            reservationId: reservationId
        )
    }

    deinit {
        _ = stop()
        radio_demod_destroy(demod)
        rtlsdr_src_destroy(sdrSource)
    }

    public func currentInfo() -> HeadlessRadioRecordingInfo {
        stateLock.lock()
        defer { stateLock.unlock() }
        return info
    }

    public func start(outputDirectory: URL, settings: ReceiverSettings, deviceKey: String = "") throws {
        let snap = currentInfo()
        let rc = rtlsdr_src_open(sdrSource, Int32(deviceIndex))
        guard rc == 0 else {
            throw NSError(
                domain: "SDRMaster.HeadlessRadioRecorder",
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
        if settings.biasTeeEnabled {
            rtlsdr_src_set_bias_tee(sdrSource, true)
        }

        let loOffset = settings.radioUpconverterOffsetHz
        let ifHz: Double = (snap.freqHz < 1_000_000 && loOffset == 0) ? -250_000.0 : 250_000.0
        // NEVER enable direct sampling on RTL-SDR Blog V4 (internal HF upconverter is handled by librtlsdr).
        let needsDirect = !isBlogV4 && (snap.freqHz < 22_000_000) && (loOffset == 0)
        rtlsdr_src_set_direct_sampling(sdrSource, Int32(needsDirect ? settings.radioDirectSamplingMode : 0))

        radio_demod_reset(demod)
        let bw: Float = (snap.mode == .wfm) ? 110_000.0 : (snap.mode == .nfm ? 12_500.0 : 5_000.0)
        radio_demod_configure(
            demod,
            2_048_000.0,
            ifHz,
            RadioModulation(rawValue: UInt32(snap.mode.rawValue)),
            settings.radioStereoEnabled,
            bw
        )

        let boxPtr = Unmanaged.passUnretained(box).toOpaque()
        radio_demod_set_audio_callback(demod, { pcm, numFrames, ud in
            guard let pcm, let ud, numFrames > 0 else { return }
            let b = Unmanaged<CallbackBox>.fromOpaque(ud).takeUnretainedValue()
            b.recorder.feedStereoFloat32(pcm, frameCount: Int(numFrames))
        }, boxPtr)

        let filename = RadioRecorder.makeFilename(
            stationName: snap.stationName,
            freqHz: snap.freqHz,
            format: snap.format,
            programTitle: snap.programTitle
        )
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let outputURL = outputDirectory.appendingPathComponent(filename)

        do {
            try recorder.start(outputURL: outputURL, format: snap.format)
        } catch {
            rtlsdr_src_close(sdrSource)
            throw error
        }

        let rawTune = Int64(snap.freqHz) + Int64(loOffset) - Int64(ifHz)
        let targetTuneHz = UInt32(max(100_000, rawTune))
        let tuneRc = rtlsdr_src_tune_freq(sdrSource, targetTuneHz)
        guard tuneRc == 0 else {
            _ = recorder.stop()
            rtlsdr_src_close(sdrSource)
            throw NSError(
                domain: "SDRMaster.HeadlessRadioRecorder",
                code: Int(tuneRc),
                userInfo: [NSLocalizedDescriptionKey: "ラジオ裏録音選局に失敗しました (code \(tuneRc))"]
            )
        }

        rtlsdr_src_start(sdrSource, { buf, len, ud in
            guard let buf, let ud else { return }
            let b = Unmanaged<CallbackBox>.fromOpaque(ud).takeUnretainedValue()
            radio_demod_feed_iq_u8(b.demod, buf, len)
        }, boxPtr)

        stateLock.lock()
        info.outputPath = outputURL.path
        info.isRecordingFile = true
        info.startTime = Date()
        let startedSnap = info
        stateLock.unlock()
        onUpdate?(startedSnap)

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            self?.pollTick()
        }
        pollTimer = timer
        timer.resume()
    }

    private func pollTick() {
        var st = RadioStatus()
        radio_demod_get_status(demod, &st)
        let bytes = recorder.bytesWritten

        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return
        }
        info.signalDbfs = st.signal_dbfs
        info.snrDb = st.snr_db
        info.bytesWritten = bytes
        let snap = info
        stateLock.unlock()
        onUpdate?(snap)
    }

    @discardableResult
    public func stop() -> URL? {
        stateLock.lock()
        if stopped {
            let existing = info.outputPath.map { URL(fileURLWithPath: $0) }
            stateLock.unlock()
            return existing
        }
        stopped = true
        stateLock.unlock()

        pollTimer?.cancel()
        pollTimer = nil
        rtlsdr_src_close(sdrSource)
        let url = recorder.stop()

        stateLock.lock()
        info.isRecordingFile = false
        if let url {
            info.outputPath = url.path
        }
        stateLock.unlock()
        return url
    }
}
