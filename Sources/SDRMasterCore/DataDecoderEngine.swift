import CIsdbtDemod
import CoreGraphics
import Foundation
import ImageIO

/// Real-time orchestrator for all 11 SDR digital/data decoders:
/// ADS-B, AIS, ACARS, APRS, D-PRS (D-STAR), Radiosonde (RS41/iMS-100),
/// METEOR-M LRPT, JMH WEFAX, NAVTEX, FT8, and Morse (CW).
@MainActor
public final class DataDecoderEngine: ObservableObject {
    @Published public var selectedMode: DataMode = .adsb {
        didSet {
            if oldValue != selectedMode {
                dataWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
                dataWaterfallImage = nil
                spectrum = Array(repeating: -90, count: 256)
            }
        }
    }
    @Published public var isRunning: Bool = false
    @Published public var statusMessage: String = "待機中"
    @Published public var activeDeviceIndex: Int? = nil
    @Published public var activeDeviceKey: String = ""
    @Published public var activeDeviceLabel: String = ""
    @Published public var activeDeviceIsBlogV4: Bool = false
    @Published public var activeEffectiveGainTenthDb: Int? = nil
    @Published public var activeTunerMaxGainTenthDb: Int = 496

    // Shared telemetry
    @Published public var signalDbfs: Float = -90
    @Published public var snrDb: Float = 0
    @Published public var spectrum: [Float] = Array(repeating: -90, count: 256)
    @Published public var dataWaterfallImage: CGImage? = nil
    @Published public var monitorAudioEnabled: Bool = false

    public var dataRfDisplayCenterHz: UInt32 {
        switch selectedMode {
        case .adsb: return 1_090_000_000
        case .ais: return 162_000_000
        case .acars: return acarsRegion.displayCenterHz
        case .vdl2: return vdl2Region.displayCenterHz
        case .aprs: return aprsMode == .dual2m ? 144_650_000 : aprsFreqHz
        case .dprs: return dprsFreqHz
        case .sonde: return sondeFreqHz
        case .meteor: return meteorFreqHz
        case .wefax: return wefaxFreqHz > 1900 ? wefaxFreqHz - 1900 : wefaxFreqHz
        case .navtex: return navtexFreqHz > 1700 ? navtexFreqHz - 1700 : navtexFreqHz
        case .ft8: return ft8FreqHz
        case .sstv: return sstvFreqHz
        case .wspr: return wsprFreqHz
        case .rtty: return rttyFreqHz
        case .ism: return ismFreqHz
        default: return 0
        }
    }

    public var dataRfTunedFreqHz: UInt32 {
        switch selectedMode {
        case .adsb: return 1_090_000_000
        case .ais: return 162_000_000
        case .acars: return acarsRegion.displayCenterHz
        case .vdl2: return vdl2Region.displayCenterHz
        case .aprs: return aprsMode == .dual2m ? 144_660_000 : aprsFreqHz
        case .dprs: return dprsFreqHz
        case .sonde: return sondeFreqHz
        case .meteor: return meteorFreqHz
        case .wefax: return wefaxFreqHz
        case .navtex: return navtexFreqHz
        case .ft8: return ft8FreqHz
        case .sstv: return sstvFreqHz
        case .wspr: return wsprFreqHz
        case .rtty: return rttyFreqHz
        case .ism: return ismFreqHz
        default: return 0
        }
    }

    public var dataRfSpanHz: Float {
        switch selectedMode {
        case .adsb: return 2_000_000
        case .vdl2: return 210_000
        case .ft8: return ft8RfSpanHz
        case .wefax, .navtex, .wspr, .rtty: return 24_000
        case .sstv: return sstvRxMod == .nfm ? 50_000 : 24_000
        default: return 256_000
        }
    }

    // Per-mode tunable parameters
    @Published public var aprsMode: AprsChannelMode = .dual2m
    @Published public var aprsFreqHz: UInt32 = 144_660_000
    @Published public var dprsFreqHz: UInt32 = 438_010_000
    @Published public var sondeFreqHz: UInt32 = 403_000_000
    @Published public var meteorFreqHz: UInt32 = 137_900_000
    @Published public var wefaxFreqHz: UInt32 = 7_795_000
    @Published public var wefaxSlantPpm: Float = 0
    @Published public var wefaxPhaseOffsetPx: Int = 0
    @Published public var navtexFreqHz: UInt32 = 424_000
    @Published public var navtexJapanese: Bool = true
    @Published public var navtexInvert: Bool = false
    @Published public var ft8FreqHz: UInt32 = 430_510_000
    @Published public var ft8RfSpanHz: Float = 50_000
    @Published public var cwBands: [CwBandPreset] = CwBandStore.load()
    @Published public var cwFreqHz: UInt32 = 433_000_000
    @Published public var cwStepHz: UInt32 = 20_000
    @Published public var cwRxMode: CwRxMode = .nfm
    @Published public var cwSquelchDbfs: Float = -100 // <= -99 means OFF
    @Published public var cwSquelchOpen: Bool = true
    @Published public var cwChannelDbfs: Float = -90
    @Published public var cwWaterfallSpanHz: Float = 50_000
    @Published public var cwWaterfallImage: CGImage? = nil
    @Published public var rfDisplayMode: RfDisplayMode = .both
    @Published public var showRadarMap: Bool = true
    @Published public var hideRadarLabels: Bool = false
    @Published public var cwToneHz: Float = 700
    @Published public var cwBandwidthHz: Float = 150
    @Published public var cwAutoTrack: Bool = true
    @Published public var cwJapaneseWabun: Bool = false
    @Published public var cwAutoDigital: Bool = false
    @Published public var amateurDigital = AmateurDigitalState()
    @Published public var amateurDigitalEvents: [DigitalVoiceEvent] = []
    @Published public var dcrState = DcrDecodedState()
    @Published public var dcrEvents: [DcrDecodedEvent] = []

    // Utility receiver (その他: エアバンド / 特小 / マリン VHF / LCR / DCR / 警察D / 消防D / 鉄道D / 鉄道A)
    @Published public var airbandPresets: [AirbandChannelPreset] = AirbandPresetStore.load()
    @Published public var airbandFreqHz: UInt32 = 118_100_000
    @Published public var airbandMod: CwRxMode = .am
    @Published public var tokushoFreqHz: UInt32 = 422_200_000
    @Published public var marineFreqHz: UInt32 = 156_800_000
    @Published public var lcrFreqHz: UInt32 = 146_984_375
    @Published public var dcrFreqHz: UInt32 = 351_287_500
    @Published public var policeDigitalFreqHz: UInt32 = 350_000_000
    @Published public var fireDigitalFreqHz: UInt32 = 263_000_000
    @Published public var railDigitalFreqHz: UInt32 = 373_500_000
    @Published public var railAnalogFreqHz: UInt32 = 373_275_000
    @Published public var utilStepHz: UInt32 = 25_000
    @Published public var utilSquelchDbfs: Float = -65
    @Published public var utilSquelchOpen: Bool = false
    @Published public var utilChannelDbfs: Float = -90
    @Published public var utilWaterfallSpanHz: Float = 100_000
    @Published public var utilWaterfallImage: CGImage? = nil
    @Published public var utilScanActive: Bool = false
    @Published public var utilScanLabel: String = ""

    public var currentUtilFreqHz: UInt32 {
        switch selectedMode {
        case .tokusho: return tokushoFreqHz
        case .marine: return marineFreqHz
        case .lcr: return lcrFreqHz
        case .dcr: return dcrFreqHz
        case .policeDigital: return policeDigitalFreqHz
        case .fireDigital: return fireDigitalFreqHz
        case .railDigital: return railDigitalFreqHz
        case .railAnalog: return railAnalogFreqHz
        default: return airbandFreqHz
        }
    }

    public var currentUtilMod: CwRxMode {
        switch selectedMode {
        case .airband: return airbandMod
        default: return .nfm
        }
    }

    // Shared audio recording state (for APRS / WEFAX / NAVTEX / FT8 / CW / Airband / Tokusho / Marine)
    @Published public var isAudioRecording: Bool = false
    @Published public var audioRecordingBytes: UInt64 = 0
    @Published public var lastAudioRecordedURL: URL? = nil
    @Published public var audioRecordingFormat: RadioAudioFormat = .m4a

    // SSTV / WSPR / RTTY-PSK31 / ISM / Panorama Scanner parameters & outputs
    @Published public var sstvFreqHz: UInt32 = 145_800_000
    @Published public var sstvRxMod: SstvRxMod = .nfm
    @Published public var sstvFormat: SstvFormat = .auto
    @Published public var sstvSlantPpm: Float = 0
    @Published public var sstvStatus = SstvStatusModel()
    @Published public var sstvImage: CGImage? = nil

    @Published public var wsprFreqHz: UInt32 = 144_489_000
    @Published public var wsprStatus = WsprStatusModel()
    @Published public var wsprSpots: [WsprSpot] = []
    @Published public var wsprWaterfallImage: CGImage? = nil

    @Published public var rttyFreqHz: UInt32 = 430_500_000
    @Published public var rttySubMode: RttyPskSubMode = .rtty
    @Published public var rttyCenterHz: Float = 1500
    @Published public var rttyBaud: Float = 45.45
    @Published public var rttyShiftHz: Float = 170
    @Published public var rttyInvert: Bool = false
    @Published public var rttyUsos: Bool = true
    @Published public var pskAfc: Bool = true
    @Published public var rttyStatus = RttyPskStatusModel()
    @Published public var rttyLiveText: String = ""
    @Published public var rttyAudioSpectrum: [Float] = Array(repeating: -90, count: 256)

    @Published public var ismFreqHz: UInt32 = 433_920_000
    @Published public var ismReadings: [IsmSensorReading] = []
    @Published public var ismBurstsDetected: UInt64 = 0
    @Published public var ismPacketsDecoded: UInt64 = 0

    @Published public var panoStartHz: UInt32 = 118_000_000
    @Published public var panoEndHz: UInt32 = 137_000_000
    @Published public var panoThresholdDb: Float = -42
    @Published public var panoLiveBins: [Float] = Array(repeating: -90, count: 512)
    @Published public var panoPeakBins: [Float] = Array(repeating: -90, count: 512)
    @Published public var panoWaterfallImage: CGImage? = nil
    @Published public var panoPeaks: [PanoPeakModel] = []
    @Published public var panoSweepProgress: Float = 0
    @Published public var panoSweepsCompleted: UInt64 = 0
    @Published public var panoCurrentHopHz: UInt32 = 118_800_000
    @Published public var panoNoiseFloorDb: Float = -85

    public func supportsAudioFeatures(for mode: DataMode) -> Bool {
        mode == .aprs || mode == .wefax || mode == .navtex || mode == .ft8 || mode == .cw ||
        mode == .sstv || mode == .wspr || mode == .rtty || mode == .dcr ||
        (mode.isUtilRadio && !mode.isDigitalMonitorOnly)
    }

    /// Dynamic HF requirement check: VHF/UHF modes do not require HF.
    public var currentModeRequiresHF: Bool {
        switch selectedMode {
        case .wefax, .navtex:
            return true
        case .ft8:
            return ft8FreqHz < 22_000_000
        case .cw:
            return cwFreqHz < 22_000_000
        case .sstv:
            return sstvFreqHz < 22_000_000
        case .wspr:
            return wsprFreqHz < 22_000_000
        case .rtty:
            return rttyFreqHz < 22_000_000
        default:
            return false
        }
    }

    // Decoded outputs
    @Published public var adsbAircraft: [AdsbAircraft] = []
    @Published public var adsbFramesValid: UInt64 = 0
    @Published public var adsbFramesFixed: UInt64 = 0

    @Published public var aisVessels: [AisVessel] = []
    @Published public var aisFramesA: UInt64 = 0
    @Published public var aisFramesB: UInt64 = 0

    @Published public var acarsMessages: [AcarsMessage] = []
    @Published public var acarsStacks: [AcarsAircraftStack] = []
    @Published public var acarsCount: UInt64 = 0
    @Published public var acarsCrcFailures: UInt64 = 0
    @Published public var acarsChanCounts: [UInt64] = [0, 0, 0, 0]
    @Published public var acarsRegion: AcarsRegion = .japan

    @Published public var vdl2Messages: [Vdl2Message] = []
    @Published public var vdl2FramesOk: UInt64 = 0
    @Published public var vdl2AcarsCount: UInt64 = 0
    @Published public var vdl2CrcFailures: UInt64 = 0
    @Published public var vdl2RsCorrected: UInt64 = 0
    @Published public var vdl2ChanCounts: [UInt64] = [0, 0, 0, 0]
    @Published public var vdl2Region: Vdl2Region = .japan
    @Published public var vdl2FilterMode: Vdl2FilterMode = .acarsAndXid

    @Published public var aprsStations: [AprsStation] = []
    @Published public var aprsPackets: [AprsPacket] = []
    @Published public var aprsFrames1200: UInt64 = 0
    @Published public var aprsFrames9600: UInt64 = 0
    @Published public var aprsCrcErrors: UInt64 = 0

    @Published public var dprsSynced: Bool = false
    @Published public var dprsHeadersOk: UInt64 = 0
    @Published public var dprsHeadersErr: UInt64 = 0
    @Published public var dprsSlowOk: UInt64 = 0
    @Published public var dprsActiveHeader: DprsHeaderModel? = nil
    @Published public var dprsStations: [DprsStation] = []
    @Published public var dprsEvents: [DprsEvent] = []

    @Published public var sondeReadings: [RadiosondeReading] = []

    @Published public var meteorTelemetry = MeteorTelemetry()
    @Published public var meteorImage: CGImage? = nil

    @Published public var wefaxStatus = WefaxStatusModel()
    @Published public var wefaxImage: CGImage? = nil

    @Published public var navtexLiveText: String = ""
    @Published public var navtexMessages: [NavtexMessage] = []
    @Published public var navtexSynced: Bool = false
    @Published public var navtexFecRepaired: UInt64 = 0

    @Published public var ft8Status = Ft8StatusModel()
    @Published public var ft8Messages: [Ft8DecodedMessage] = []
    @Published public var ft8WaterfallImage: CGImage? = nil

    @Published public var cwStatus = CwStatusModel()
    @Published public var cwLiveText: String = ""
    @Published public var cwAudioSpectrum: [Float] = Array(repeating: -90, count: 128)

    @Published public var lastSavedPath: String? = nil

    /// Hook for forwarding 48 kHz monitor audio (WEFAX / NAVTEX / APRS / CW / FT8)
    public var onAudioSamples: ((UnsafePointer<Float>, Int) -> Void)?
    /// Device coordination hooks provided by ReceiverEngine
    public var requestDevice: ((Bool) -> (index: Int, key: String, label: String, isBlogV4: Bool, settings: ReceiverSettings)?)?
    public var onDeviceReleased: ((Int) -> Void)?

    // Native handles
    private let sdrSource: OpaquePointer
    private let adsbDemod: OpaquePointer
    private let aisDemod: OpaquePointer
    private let acarsDemod: OpaquePointer
    private let vdl2Demod: OpaquePointer
    private let aprsDemod: OpaquePointer
    private let dprsDemod: OpaquePointer
    private let sondeDemod: OpaquePointer
    private let meteorDemod: OpaquePointer
    private let usbDemod: OpaquePointer // radio_demod in USB mode for WEFAX/NAVTEX/FT8/CW
    private let wefaxDemod: OpaquePointer
    private let navtexDemod: OpaquePointer
    private let ft8Demod: OpaquePointer
    private let cwDemod: OpaquePointer
    private let dvC4fmDemod: OpaquePointer
    private let dcrDemod: OpaquePointer
    private let sstvDemod: OpaquePointer
    private let wsprDemod: OpaquePointer
    private let rttyPskDemod: OpaquePointer
    private let ismDemod: OpaquePointer
    private let panoScanner: OpaquePointer

    private var sstvPixels: [UInt8] = []
    private var sstvImgWidth: Int = 0
    private var sstvImgHeight: Int = 0
    private var sstvDirty = false
    private let wsprWfWidth = 256
    private let wsprWfHeight = 100
    private var wsprWfPixels: [UInt8] = []
    private let panoWfWidth = 512
    private let panoWfHeight = 140
    private var panoWfPixels: [UInt8] = []

    private var adsbTable: [String: AdsbAircraft] = [:]
    private var aisTable: [UInt32: AisVessel] = [:]
    private var acarsTable: [String: AcarsAircraftStack] = [:]
    private var aprsTable: [String: AprsStation] = [:]
    private var dprsTable: [String: DprsStation] = [:]
    private var sondeTable: [String: RadiosondeReading] = [:]
    private let navtexAcc = NavtexAccumulator()
    private let dprsAcc = DprsStreamAccumulator()
    private let amateurDprsAcc = DprsStreamAccumulator()
    private let dataRecorder = RadioRecorder()

    // Image backing buffers
    private var wefaxPixels: [UInt8] = []
    private let wefaxWidth = 1809
    private var wefaxDirty = false

    private var meteorPixels: [UInt8] = []
    private let meteorWidth = 1568
    private var meteorDirty = false

    private let ft8WfWidth = 256
    private let ft8WfHeight = 120
    private var ft8WfPixels: [UInt8] = []
    private var ft8WfFloorDb: Float = -55.0

    public var cwDisplayCenterHz: UInt32 {
        if cwRxMode == .cwUsb {
            let off = UInt32(max(0, cwToneHz.rounded()))
            return cwFreqHz > off ? cwFreqHz - off : cwFreqHz
        }
        return cwFreqHz
    }

    private let cwWfWidth = 256
    private let cwWfHeight = 120
    private var cwWfPixels: [UInt8] = []
    private var utilWfPixels: [UInt8] = []
    private var dataWfPixels: [UInt8] = []
    private var activeLoOffsetHz: Int64 = 0
    private var appliedAutoGain: Bool? = nil
    private var appliedManualGain: Int? = nil
    private var appliedPpm: Int? = nil
    private var appliedBiasTee: Bool? = nil

    private var utilScanQueue: [(label: String, freqHz: UInt32, mod: CwRxMode)] = []
    private var utilScanIndex: Int = 0
    private var utilScanDwellTicks: Int = 0
    private var utilScanHangTicks: Int = 0

    private var pollTimer: Timer?
    private let bridge = DataCallbackBridge()
    private var lastDataMode: DataMode = .adsb
    private var lastAmateurMode: DataMode = .cw
    private var lastOtherMode: DataMode = .airband

    public func switchSection(_ section: DataSection) {
        switch selectedMode.section {
        case .data: lastDataMode = selectedMode
        case .amateur: lastAmateurMode = selectedMode
        case .other: lastOtherMode = selectedMode
        }
        let target: DataMode
        switch section {
        case .data: target = lastDataMode
        case .amateur: target = lastAmateurMode
        case .other: target = lastOtherMode
        }
        if selectedMode != target {
            if isRunning { stop() }
            selectedMode = target
        }
    }

    private final class DataCallbackBridge: @unchecked Sendable {
        var mode: DataMode = .adsb
        var adsbDemod: OpaquePointer!
        var aisDemod: OpaquePointer!
        var acarsDemod: OpaquePointer!
        var vdl2Demod: OpaquePointer!
        var aprsDemod: OpaquePointer!
        var dprsDemod: OpaquePointer!
        var sondeDemod: OpaquePointer!
        var meteorDemod: OpaquePointer!
        var usbDemod: OpaquePointer!
        var wefaxDemod: OpaquePointer!
        var navtexDemod: OpaquePointer!
        var ft8Demod: OpaquePointer!
        var cwDemod: OpaquePointer!
        var dvC4fmDemod: OpaquePointer!
        var dcrDemod: OpaquePointer!
        var sstvDemod: OpaquePointer!
        var wsprDemod: OpaquePointer!
        var rttyPskDemod: OpaquePointer!
        var ismDemod: OpaquePointer!
        var panoScanner: OpaquePointer!
        var dataRecorder: RadioRecorder!
        var cwRxMode: CwRxMode = .nfm
        var cwAutoDigital: Bool = false
        var monitorAudio: Bool = false
        var onAudio: ((UnsafePointer<Float>, Int) -> Void)?

        var onAdsbFrame: (([UInt8], Float) -> Void)?
        var onAisFrame: (([UInt8], Int, Float) -> Void)?
        var onAcarsFrame: (([UInt8], UInt32, Float) -> Void)?
        var onVdl2Frame: (([UInt8], UInt32, Float, Float) -> Void)?
        var onAprsFrame: (([UInt8], Int, UInt32, Float) -> Void)?
        var onDprsHeader: ((DprsHeaderModel) -> Void)?
        var onDprsSlowData: ((Int, [UInt8]) -> Void)?
        var onAmDvHeader: ((DprsHeaderModel) -> Void)?
        var onAmDvSlowData: ((Int, [UInt8]) -> Void)?
        var onAmYsfFrame: ((Int, Int, Int, String, String, String, String, String, Bool, Double, Double) -> Void)?
        var onDcrEvent: ((DcrDecodedEvent) -> Void)?
        var onSondeReading: ((SondeReading) -> Void)?
        var onMeteorLine: (([UInt8], Int, Int) -> Void)?
        var onWefaxLine: (([UInt8], Int, Int) -> Void)?
        var onNavtexChar: ((String) -> Void)?
        var onFt8Message: ((Ft8Message) -> Void)?
        var onCwChar: ((String) -> Void)?
        var onSstvLine: (([UInt8], Int, Int, Int, Int) -> Void)?
        var onWsprSpot: ((WsprSpotC) -> Void)?
        var onRttyChar: ((String) -> Void)?
        var onIsmEvent: ((IsmEventC) -> Void)?
        var onPanoRetune: ((UInt32) -> Void)?

        var monoScratch: [Float] = []
    }

    public init() {
        sdrSource = rtlsdr_src_create()
        adsbDemod = adsb_demod_create()
        aisDemod = ais_demod_create()
        acarsDemod = acars_demod_create()
        vdl2Demod = vdl2_demod_create()
        aprsDemod = aprs_demod_create()
        dprsDemod = dprs_demod_create()
        sondeDemod = sonde_demod_create()
        meteorDemod = meteor_demod_create()
        usbDemod = radio_demod_create()
        wefaxDemod = wefax_demod_create()
        navtexDemod = navtex_demod_create()
        ft8Demod = ft8_demod_create()
        cwDemod = cw_demod_create()
        dvC4fmDemod = dv_c4fm_demod_create()
        dcrDemod = dcr_demod_create()
        sstvDemod = sstv_demod_create()
        wsprDemod = wspr_demod_create()
        rttyPskDemod = rtty_psk_demod_create()
        ismDemod = ism_demod_create()
        panoScanner = pano_scanner_create()

        ft8WfPixels = Array(repeating: 0, count: ft8WfWidth * ft8WfHeight * 3)
        cwWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
        utilWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
        dataWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
        wsprWfPixels = Array(repeating: 0, count: wsprWfWidth * wsprWfHeight * 3)
        panoWfPixels = Array(repeating: 0, count: panoWfWidth * panoWfHeight * 3)

        bridge.adsbDemod = adsbDemod
        bridge.aisDemod = aisDemod
        bridge.acarsDemod = acarsDemod
        bridge.vdl2Demod = vdl2Demod
        bridge.aprsDemod = aprsDemod
        bridge.dprsDemod = dprsDemod
        bridge.sondeDemod = sondeDemod
        bridge.meteorDemod = meteorDemod
        bridge.usbDemod = usbDemod
        bridge.wefaxDemod = wefaxDemod
        bridge.navtexDemod = navtexDemod
        bridge.ft8Demod = ft8Demod
        bridge.cwDemod = cwDemod
        bridge.dvC4fmDemod = dvC4fmDemod
        bridge.dcrDemod = dcrDemod
        bridge.sstvDemod = sstvDemod
        bridge.wsprDemod = wsprDemod
        bridge.rttyPskDemod = rttyPskDemod
        bridge.ismDemod = ismDemod
        bridge.panoScanner = panoScanner
        bridge.dataRecorder = dataRecorder
        bridge.cwRxMode = cwRxMode
        bridge.cwAutoDigital = cwAutoDigital

        refreshMbeInfo()

        let ptr = Unmanaged.passUnretained(bridge).toOpaque()

        adsb_demod_set_callback(adsbDemod, { bytes, len, dbfs, _, ud in
            guard let bytes, let ud, len > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: bytes, count: Int(len)))
            b.onAdsbFrame?(arr, dbfs)
        }, ptr)

        ais_demod_set_callback(aisDemod, { payload, len, chan, rssi, ud in
            guard let payload, let ud, len > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: payload, count: Int(len)))
            b.onAisFrame?(arr, Int(chan), rssi)
        }, ptr)

        acars_demod_set_callback(acarsDemod, { bytes, len, freq, dbfs, ud in
            guard let bytes, let ud, len > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: bytes, count: Int(len)))
            b.onAcarsFrame?(arr, freq, dbfs)
        }, ptr)

        vdl2_demod_set_callback(vdl2Demod, { bytes, len, freq, dbfs, ppm, ud in
            guard let bytes, let ud, len > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: bytes, count: Int(len)))
            b.onVdl2Frame?(arr, freq, dbfs, ppm)
        }, ptr)

        aprs_demod_set_callback(aprsDemod, { bytes, len, baud, freq, rssi, ud in
            guard let bytes, let ud, len > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: bytes, count: Int(len)))
            b.onAprsFrame?(arr, Int(baud), freq, rssi)
        }, ptr)

        aprs_demod_set_audio_callback(aprsDemod, { stereo, frames, ud in
            guard let stereo, let ud, frames > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            if b.mode == .aprs {
                b.dataRecorder.feedStereoFloat32(stereo, frameCount: Int(frames))
                if b.monitorAudio {
                    b.onAudio?(stereo, Int(frames))
                }
            }
        }, ptr)

        dprs_demod_set_callbacks(dprsDemod, { hdrPtr, ud in
            guard let hdrPtr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let h = hdrPtr.pointee
            let model = DprsHeaderModel(
                myCall: withUnsafeBytes(of: h.my_call) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                myExt: withUnsafeBytes(of: h.my_ext) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                yourCall: withUnsafeBytes(of: h.your_call) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                rpt1: withUnsafeBytes(of: h.rpt1) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                rpt2: withUnsafeBytes(of: h.rpt2) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                rssiDbfs: h.rssi_dbfs
            )
            b.onDprsHeader?(model)
        }, { kind, bytes, len, ud in
            guard let bytes, let ud, len > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: bytes, count: Int(len)))
            b.onDprsSlowData?(Int(kind), arr)
        }, ptr)

        sonde_demod_set_callback(sondeDemod, { readingPtr, ud in
            guard let readingPtr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onSondeReading?(readingPtr.pointee)
        }, ptr)

        meteor_demod_set_line_callback(meteorDemod, { rgb, width, idx, ud in
            guard let rgb, let ud, width > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: rgb, count: Int(width) * 3))
            b.onMeteorLine?(arr, Int(width), Int(idx))
        }, ptr)

        wefax_demod_set_line_callback(wefaxDemod, { px, width, idx, ud in
            guard let px, let ud, width > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: px, count: Int(width)))
            b.onWefaxLine?(arr, Int(width), Int(idx))
        }, ptr)

        navtex_demod_set_char_callback(navtexDemod, { cstr, ud in
            guard let cstr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onNavtexChar?(String(cString: cstr))
        }, ptr)

        ft8_demod_set_callback(ft8Demod, { msgPtr, ud in
            guard let msgPtr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onFt8Message?(msgPtr.pointee)
        }, ptr)

        cw_demod_set_char_callback(cwDemod, { cstr, ud in
            guard let cstr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onCwChar?(String(cString: cstr))
        }, ptr)

        sstv_demod_set_callback(sstvDemod, { rgb, width, lineIdx, totalLines, modeId, ud in
            guard let rgb, let ud, width > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let arr = Array(UnsafeBufferPointer(start: rgb, count: Int(width) * 3))
            b.onSstvLine?(arr, Int(width), Int(lineIdx), Int(totalLines), Int(modeId))
        }, ptr)

        wspr_demod_set_callback(wsprDemod, { spotPtr, ud in
            guard let spotPtr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onWsprSpot?(spotPtr.pointee)
        }, ptr)

        rtty_psk_demod_set_callback(rttyPskDemod, { cstr, ud in
            guard let cstr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onRttyChar?(String(cString: cstr))
        }, ptr)

        ism_demod_set_callback(ismDemod, { evPtr, ud in
            guard let evPtr, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onIsmEvent?(evPtr.pointee)
        }, ptr)

        pano_scanner_set_retune_callback(panoScanner, { nextHz, ud in
            guard let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            b.onPanoRetune?(nextHz)
        }, ptr)

        radio_demod_set_audio_callback(usbDemod, { stereo, frames, ud in
            guard let stereo, let ud, frames > 0 else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            let n = Int(frames)
            if b.monoScratch.count < n {
                b.monoScratch = [Float](repeating: 0, count: n)
            }
            for i in 0..<n {
                b.monoScratch[i] = stereo[i * 2]
            }
            switch b.mode {
            case .wefax:
                b.monoScratch.withUnsafeBufferPointer { buf in
                    wefax_demod_feed_audio_48k(b.wefaxDemod, buf.baseAddress, frames)
                }
            case .navtex:
                b.monoScratch.withUnsafeBufferPointer { buf in
                    navtex_demod_feed_audio_48k(b.navtexDemod, buf.baseAddress, frames)
                }
            case .ft8:
                let nowUtc = Date().timeIntervalSince1970
                b.monoScratch.withUnsafeBufferPointer { buf in
                    ft8_demod_feed_audio_48k(b.ft8Demod, buf.baseAddress, frames, nowUtc)
                }
            case .sstv:
                b.monoScratch.withUnsafeBufferPointer { buf in
                    sstv_demod_feed_audio_48k(b.sstvDemod, buf.baseAddress, frames)
                }
            case .wspr:
                let nowUtc = Date().timeIntervalSince1970
                b.monoScratch.withUnsafeBufferPointer { buf in
                    wspr_demod_feed_audio_48k(b.wsprDemod, buf.baseAddress, frames, nowUtc)
                }
            case .rtty:
                b.monoScratch.withUnsafeBufferPointer { buf in
                    rtty_psk_demod_feed_audio_48k(b.rttyPskDemod, buf.baseAddress, frames)
                }
            case .cw:
                if b.cwRxMode == .cwUsb {
                    b.monoScratch.withUnsafeBufferPointer { buf in
                        cw_demod_feed_audio_48k(b.cwDemod, buf.baseAddress, frames)
                    }
                }
                let digitalSuppress = (b.cwRxMode == .dv || b.cwRxMode == .c4fm ||
                    (b.cwAutoDigital && b.cwRxMode == .nfm && dv_c4fm_demod_is_digital_active(b.dvC4fmDemod)))
                if digitalSuppress {
                    return
                }
            default:
                break
            }
            if b.mode == .dcr || b.mode.isDigitalMonitorOnly {
                return
            }
            b.dataRecorder.feedStereoFloat32(stereo, frameCount: n)
            if b.monitorAudio {
                b.onAudio?(stereo, n)
            }
        }, ptr)

        dv_c4fm_demod_set_callbacks(
            dvC4fmDemod,
            { stereo, frames, ud in
                guard let stereo, let ud, frames > 0 else { return }
                let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
                guard b.mode == .cw else { return }
                b.dataRecorder.feedStereoFloat32(stereo, frameCount: Int(frames))
                if b.monitorAudio {
                    b.onAudio?(stereo, Int(frames))
                }
            },
            { hdrPtr, ud in
                guard let hdrPtr, let ud else { return }
                let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
                let h = hdrPtr.pointee
                let model = DprsHeaderModel(
                    myCall: withUnsafeBytes(of: h.my_call) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                    myExt: withUnsafeBytes(of: h.my_ext) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                    yourCall: withUnsafeBytes(of: h.your_call) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                    rpt1: withUnsafeBytes(of: h.rpt1) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                    rpt2: withUnsafeBytes(of: h.rpt2) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) },
                    rssiDbfs: h.rssi_dbfs
                )
                b.onAmDvHeader?(model)
            },
            { kind, bytes, len, ud in
                guard let bytes, let ud, len > 0 else { return }
                let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
                let arr = Array(UnsafeBufferPointer(start: bytes, count: Int(len)))
                b.onAmDvSlowData?(Int(kind), arr)
            },
            { infoPtr, ud in
                guard let infoPtr, let ud else { return }
                let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
                let info = infoPtr.pointee
                let src = withUnsafeBytes(of: info.src) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                let dest = withUnsafeBytes(of: info.dest) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                let dl = withUnsafeBytes(of: info.downlink) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                let ul = withUnsafeBytes(of: info.uplink) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                let rid = withUnsafeBytes(of: info.radio_id) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                b.onAmYsfFrame?(Int(info.fi), Int(info.dt), Int(info.dg_id), src, dest, dl, ul, rid, info.has_gps, info.lat_deg, info.lon_deg)
            },
            ptr
        )

        wireBridgeHandlers()
    }

    deinit {
        pollTimer?.invalidate()
        rtlsdr_src_close(sdrSource)
        adsb_demod_destroy(adsbDemod)
        ais_demod_destroy(aisDemod)
        acars_demod_destroy(acarsDemod)
        vdl2_demod_destroy(vdl2Demod)
        aprs_demod_destroy(aprsDemod)
        dprs_demod_destroy(dprsDemod)
        sonde_demod_destroy(sondeDemod)
        meteor_demod_destroy(meteorDemod)
        radio_demod_destroy(usbDemod)
        wefax_demod_destroy(wefaxDemod)
        navtex_demod_destroy(navtexDemod)
        ft8_demod_destroy(ft8Demod)
        cw_demod_destroy(cwDemod)
        dv_c4fm_demod_destroy(dvC4fmDemod)
        dcr_demod_destroy(dcrDemod)
        sstv_demod_destroy(sstvDemod)
        wspr_demod_destroy(wsprDemod)
        rtty_psk_demod_destroy(rttyPskDemod)
        ism_demod_destroy(ismDemod)
        pano_scanner_destroy(panoScanner)
    }

    private func wireBridgeHandlers() {
        bridge.onSstvLine = { [weak self] rgb, width, lineIdx, totalLines, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.sstvImgWidth != width || self.sstvImgHeight != totalLines || lineIdx == 0 {
                    self.sstvImgWidth = width
                    self.sstvImgHeight = totalLines
                    self.sstvPixels = Array(repeating: 0, count: width * totalLines * 3)
                }
                if lineIdx >= 0 && lineIdx < totalLines {
                    let dstOff = lineIdx * width * 3
                    if dstOff + rgb.count <= self.sstvPixels.count {
                        self.sstvPixels.replaceSubrange(dstOff..<(dstOff + rgb.count), with: rgb)
                        self.sstvDirty = true
                    }
                }
            }
        }

        bridge.onWsprSpot = { [weak self] sp in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var s = sp
                let call = withUnsafePointer(to: &s.callsign) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
                let grid = withUnsafePointer(to: &s.grid) { $0.withMemoryRebound(to: CChar.self, capacity: 8) { String(cString: $0) } }
                let spot = WsprSpot(
                    timestamp: Date(timeIntervalSince1970: sp.utc_epoch_sec),
                    snrDb: sp.snr_db,
                    dtSec: sp.dt_sec,
                    freqHz: sp.freq_hz,
                    callsign: call,
                    grid: grid,
                    powerDbm: Int(sp.power_dbm),
                    bandFreqHz: self.wsprFreqHz
                )
                self.wsprSpots.insert(spot, at: 0)
                if self.wsprSpots.count > 300 {
                    self.wsprSpots.removeLast(self.wsprSpots.count - 300)
                }
            }
        }

        bridge.onRttyChar = { [weak self] ch in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.rttyLiveText.append(ch)
                if self.rttyLiveText.count > 8000 {
                    self.rttyLiveText = String(self.rttyLiveText.suffix(6000))
                }
            }
        }

        bridge.onIsmEvent = { [weak self] raw in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var e = raw
                let proto = withUnsafePointer(to: &e.protocol) { $0.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) } }
                let devId = withUnsafePointer(to: &e.device_id) { $0.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) } }
                let state = withUnsafePointer(to: &e.state_text) { $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) } }
                let hex = withUnsafePointer(to: &e.raw_hex) { $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) } }
                let reading = IsmSensorReading(
                    protocolName: proto,
                    deviceId: devId,
                    channel: Int(e.channel),
                    hasTemp: e.has_temp,
                    tempC: e.temp_c,
                    hasHumidity: e.has_humidity,
                    humidityPct: Int(e.humidity_pct),
                    batteryOk: Int(e.battery_ok),
                    stateText: state,
                    rawHex: hex,
                    pulseCount: Int(e.pulse_count),
                    rssiDbfs: e.rssi_dbfs,
                    freqHz: e.freq_hz
                )
                self.ismReadings.insert(reading, at: 0)
                if self.ismReadings.count > 200 {
                    self.ismReadings.removeLast(self.ismReadings.count - 200)
                }
            }
        }

        bridge.onPanoRetune = { [weak self] nextHz in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.selectedMode == .scanner else { return }
                _ = rtlsdr_src_tune_freq(self.sdrSource, nextHz)
                pano_scanner_confirm_retune(self.panoScanner, nextHz)
            }
        }
        bridge.onAdsbFrame = { [weak self] bytes, dbfs in
            Task { @MainActor [weak self] in
                guard let self else { return }
                AdsbParser.parseFrame(bytes, signalDbfs: dbfs, into: &self.adsbTable)
                self.adsbAircraft = self.adsbTable.values.sorted { $0.lastSeen > $1.lastSeen }
            }
        }

        bridge.onAisFrame = { [weak self] bytes, chan, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                AisParser.parsePayload(bytes, channel: chan == 0 ? "A" : "B", into: &self.aisTable)
                self.aisVessels = self.aisTable.values.sorted { $0.lastSeen > $1.lastSeen }
            }
        }

        bridge.onAcarsFrame = { [weak self] bytes, freq, dbfs in
            Task { @MainActor [weak self] in
                guard let self, let msg = AcarsParser.parseFrame(bytes, freqHz: freq, signalDbfs: dbfs) else { return }
                self.acarsMessages.insert(msg, at: 0)
                if self.acarsMessages.count > 500 {
                    self.acarsMessages.removeLast(self.acarsMessages.count - 500)
                }
                AcarsStackAggregator.ingest(msg, into: &self.acarsTable)
                self.acarsStacks = self.acarsTable.values.sorted { $0.lastSeen > $1.lastSeen }
            }
        }

        bridge.onVdl2Frame = { [weak self] bytes, freq, dbfs, ppm in
            Task { @MainActor [weak self] in
                guard let self,
                      let msg = Vdl2Parser.parseAvlcFrame(bytes, freqHz: freq, signalDbfs: dbfs, ppm: ppm) else {
                    return
                }
                if msg.isAcars {
                    self.vdl2AcarsCount += 1
                }
                self.vdl2Messages.insert(msg, at: 0)
                if self.vdl2Messages.count > 300 {
                    self.vdl2Messages.removeLast(self.vdl2Messages.count - 300)
                }
            }
        }

        bridge.onAprsFrame = { [weak self] bytes, baud, freq, rssi in
            Task { @MainActor [weak self] in
                guard let self,
                      let pkt = AprsParser.parseAx25Frame(bytes, baudRate: baud, freqHz: freq, rssiDbfs: rssi) else {
                    return
                }
                self.aprsPackets.insert(pkt, at: 0)
                if self.aprsPackets.count > 300 {
                    self.aprsPackets.removeLast(self.aprsPackets.count - 300)
                }
                var st = self.aprsTable[pkt.source] ?? AprsStation(callsign: pkt.source)
                st.packetType = pkt.packetType
                if !pkt.symbol.isEmpty { st.symbol = pkt.symbol }
                if let lat = pkt.latitude, let lon = pkt.longitude {
                    st.latitude = lat
                    st.longitude = lon
                }
                if let alt = pkt.altitudeM { st.altitudeM = alt }
                if let spd = pkt.speedKt { st.speedKt = spd }
                if let crs = pkt.courseDeg { st.courseDeg = crs }
                if !pkt.comment.isEmpty { st.comment = pkt.comment }
                st.lastBaud = baud
                st.lastFreqHz = freq
                st.rssiDbfs = rssi
                st.viaIgate = pkt.viaIgate
                st.packetCount += 1
                st.lastSeen = pkt.timestamp
                self.aprsTable[pkt.source] = st
                self.aprsStations = self.aprsTable.values.sorted { $0.lastSeen > $1.lastSeen }
            }
        }

        bridge.onDprsHeader = { [weak self] hdr in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.dprsActiveHeader = hdr
                let ev = DprsEvent(
                    kind: "HEADER",
                    callsign: hdr.fullMyCall,
                    text: "YOUR:\(hdr.yourCall) RPT1:\(hdr.rpt1) RPT2:\(hdr.rpt2)"
                )
                self.dprsEvents.insert(ev, at: 0)
                if self.dprsEvents.count > 300 {
                    self.dprsEvents.removeLast(self.dprsEvents.count - 300)
                }
            }
        }

        bridge.onDprsSlowData = { [weak self] kind, bytes in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if kind == 1 {
                    // 20-char short message
                    let text = String(bytes: bytes, encoding: .isoLatin1)?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\0\r\n ")) ?? ""
                    guard !text.isEmpty else { return }
                    let call = self.dprsActiveHeader?.fullMyCall ?? "D-STAR"
                    self.dprsEvents.insert(DprsEvent(kind: "MSG", callsign: call, text: text), at: 0)
                    if var st = self.dprsTable[call] {
                        st.message = text
                        st.lastSeen = Date()
                        self.dprsTable[call] = st
                        self.dprsStations = self.dprsTable.values.sorted { $0.lastSeen > $1.lastSeen }
                    }
                    if self.dprsEvents.count > 300 {
                        self.dprsEvents.removeLast(self.dprsEvents.count - 300)
                    }
                    return
                }

                // kind == 0: GPS / D-PRS stream
                let lines = self.dprsAcc.append(bytes)
                for line in lines {
                    if let pkt = DprsParser.parseGpsA(line, freqHz: self.dprsFreqHz) {
                        var st = self.dprsTable[pkt.source] ?? DprsStation(callsign: pkt.source)
                        st.sourceKind = "GPS-A"
                        if let lat = pkt.latitude, let lon = pkt.longitude {
                            st.latitude = lat
                            st.longitude = lon
                        }
                        if let alt = pkt.altitudeM { st.altitudeM = alt }
                        if let spd = pkt.speedKt { st.speedKt = spd }
                        if let crs = pkt.courseDeg { st.courseDeg = crs }
                        if !pkt.comment.isEmpty { st.message = pkt.comment }
                        st.packetCount += 1
                        st.lastSeen = pkt.timestamp
                        self.dprsTable[pkt.source] = st
                        self.dprsStations = self.dprsTable.values.sorted { $0.lastSeen > $1.lastSeen }
                        self.dprsEvents.insert(
                            DprsEvent(
                                kind: "GPS-A",
                                callsign: pkt.source,
                                text: pkt.info,
                                latitude: pkt.latitude,
                                longitude: pkt.longitude
                            ),
                            at: 0
                        )
                    } else if let nmea = DprsParser.parseNmea(line) {
                        let call = self.dprsActiveHeader?.fullMyCall ?? "NMEA"
                        var st = self.dprsTable[call] ?? DprsStation(callsign: call)
                        st.sourceKind = nmea.sentence
                        st.latitude = nmea.lat
                        st.longitude = nmea.lon
                        if let alt = nmea.altitudeM { st.altitudeM = alt }
                        if let spd = nmea.speedKt { st.speedKt = spd }
                        if let crs = nmea.courseDeg { st.courseDeg = crs }
                        st.packetCount += 1
                        st.lastSeen = Date()
                        self.dprsTable[call] = st
                        self.dprsStations = self.dprsTable.values.sorted { $0.lastSeen > $1.lastSeen }
                        self.dprsEvents.insert(
                            DprsEvent(
                                kind: "NMEA",
                                callsign: call,
                                text: line.trimmingCharacters(in: .whitespacesAndNewlines),
                                latitude: nmea.lat,
                                longitude: nmea.lon
                            ),
                            at: 0
                        )
                    }
                    if self.dprsEvents.count > 300 {
                        self.dprsEvents.removeLast(self.dprsEvents.count - 300)
                    }
                }
            }
        }

        bridge.onSondeReading = { [weak self] r in
            let serial = withUnsafeBytes(of: r.serial) { ptr in
                String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
            }
            let typeStr = (r.type == SONDE_TYPE_RS41.rawValue) ? "RS41" : "iMS-100"
            Task { @MainActor [weak self] in
                guard let self else { return }
                let item = RadiosondeReading(
                    sondeType: typeStr,
                    serial: serial,
                    frameNumber: r.frame_num,
                    hasGps: r.has_gps,
                    latitude: r.latitude_deg,
                    longitude: r.longitude_deg,
                    altitudeM: r.altitude_m,
                    speedMs: r.speed_ms,
                    climbMs: r.climb_ms,
                    hasWx: r.has_wx,
                    tempC: r.temp_c,
                    humidityPct: r.humidity_pct,
                    batteryV: r.battery_v,
                    freqHz: self.sondeFreqHz,
                    snrDb: r.snr_db
                )
                self.sondeTable[serial] = item
                self.sondeReadings = self.sondeTable.values.sorted { $0.timestamp > $1.timestamp }
            }
        }

        bridge.onMeteorLine = { [weak self] rgb, width, _ in
            Task { @MainActor [weak self] in
                guard let self, width == self.meteorWidth else { return }
                self.meteorPixels.append(contentsOf: rgb)
                let maxRows = 1200
                let maxBytes = maxRows * self.meteorWidth * 3
                if self.meteorPixels.count > maxBytes {
                    self.meteorPixels.removeFirst(self.meteorPixels.count - maxBytes)
                }
                self.meteorDirty = true
            }
        }

        bridge.onWefaxLine = { [weak self] px, width, _ in
            Task { @MainActor [weak self] in
                guard let self, width == self.wefaxWidth else { return }
                self.wefaxPixels.append(contentsOf: px)
                let maxRows = 1600
                let maxBytes = maxRows * self.wefaxWidth
                if self.wefaxPixels.count > maxBytes {
                    self.wefaxPixels.removeFirst(self.wefaxPixels.count - maxBytes)
                }
                self.wefaxDirty = true
            }
        }

        bridge.onNavtexChar = { [weak self] str in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.navtexAcc.append(str)
                self.navtexLiveText = self.navtexAcc.liveText
                self.navtexMessages = self.navtexAcc.messages
            }
        }

        bridge.onFt8Message = { [weak self] m in
            let text = withUnsafeBytes(of: m.text) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let callTo = withUnsafeBytes(of: m.call_to) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let callDe = withUnsafeBytes(of: m.call_de) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let extra = withUnsafeBytes(of: m.extra) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let ts = Date(timeIntervalSince1970: m.utc_epoch_sec)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let item = Ft8DecodedMessage(
                    timestamp: ts,
                    snrDb: m.snr_db,
                    dtSec: m.dt_sec,
                    freqHz: m.freq_hz,
                    text: text,
                    callTo: callTo,
                    callDe: callDe,
                    extra: extra,
                    bandFreqHz: self.ft8FreqHz
                )
                self.ft8Messages.insert(item, at: 0)
                if self.ft8Messages.count > 400 {
                    self.ft8Messages.removeLast(self.ft8Messages.count - 400)
                }
            }
        }

        bridge.onCwChar = { [weak self] str in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cwLiveText.append(str)
                if self.cwLiveText.count > 6000 {
                    self.cwLiveText.removeFirst(self.cwLiveText.count - 6000)
                }
            }
        }

        bridge.onAmDvHeader = { [weak self] hdr in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.amateurDigital.dvMyCall = hdr.fullMyCall
                self.amateurDigital.dvYourCall = hdr.yourCall
                self.amateurDigital.dvRpt1 = hdr.rpt1
                self.amateurDigital.dvRpt2 = hdr.rpt2
                let ev = DigitalVoiceEvent(
                    protocolName: "DV",
                    kind: "HEADER",
                    callsign: hdr.fullMyCall,
                    detail: "YOUR:\(hdr.yourCall) RPT1:\(hdr.rpt1) RPT2:\(hdr.rpt2)"
                )
                self.amateurDigitalEvents.insert(ev, at: 0)
                if self.amateurDigitalEvents.count > 200 {
                    self.amateurDigitalEvents.removeLast(self.amateurDigitalEvents.count - 200)
                }
            }
        }

        bridge.onAmDvSlowData = { [weak self] kind, bytes in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if kind == 1 {
                    let text = String(bytes: bytes, encoding: .isoLatin1)?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\0\r\n ")) ?? ""
                    guard !text.isEmpty else { return }
                    self.amateurDigital.dvMessage = text
                    let call = self.amateurDigital.dvMyCall.isEmpty ? "D-STAR" : self.amateurDigital.dvMyCall
                    self.amateurDigitalEvents.insert(
                        DigitalVoiceEvent(protocolName: "DV", kind: "MSG", callsign: call, detail: text),
                        at: 0
                    )
                } else {
                    let lines = self.amateurDprsAcc.append(bytes)
                    for line in lines {
                        if let pkt = DprsParser.parseGpsA(line, freqHz: self.cwFreqHz),
                           let lat = pkt.latitude, let lon = pkt.longitude {
                            self.amateurDigital.dvHasGps = true
                            self.amateurDigital.dvLatDeg = lat
                            self.amateurDigital.dvLonDeg = lon
                            self.amateurDigitalEvents.insert(
                                DigitalVoiceEvent(
                                    protocolName: "DV",
                                    kind: "GPS-A",
                                    callsign: pkt.source,
                                    detail: String(format: "%.4f, %.4f %@", lat, lon, pkt.comment)
                                ),
                                at: 0
                            )
                        } else if let nmea = DprsParser.parseNmea(line) {
                            self.amateurDigital.dvHasGps = true
                            self.amateurDigital.dvLatDeg = nmea.lat
                            self.amateurDigital.dvLonDeg = nmea.lon
                            let call = self.amateurDigital.dvMyCall.isEmpty ? "NMEA" : self.amateurDigital.dvMyCall
                            self.amateurDigitalEvents.insert(
                                DigitalVoiceEvent(
                                    protocolName: "DV",
                                    kind: "NMEA",
                                    callsign: call,
                                    detail: String(format: "%.4f, %.4f", nmea.lat, nmea.lon)
                                ),
                                at: 0
                            )
                        }
                    }
                }
                if self.amateurDigitalEvents.count > 200 {
                    self.amateurDigitalEvents.removeLast(self.amateurDigitalEvents.count - 200)
                }
            }
        }

        bridge.onAmYsfFrame = { [weak self] fi, dt, dgId, src, dest, dl, ul, rid, hasGps, lat, lon in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let prevSrc = self.amateurDigital.ysfSrc
                let prevDest = self.amateurDigital.ysfDest
                let prevDl = self.amateurDigital.ysfDownlink
                self.amateurDigital.ysfFi = fi
                self.amateurDigital.ysfDt = dt
                self.amateurDigital.ysfDgId = dgId
                if !src.isEmpty { self.amateurDigital.ysfSrc = src }
                if !dest.isEmpty { self.amateurDigital.ysfDest = dest }
                if !dl.isEmpty { self.amateurDigital.ysfDownlink = dl }
                if !ul.isEmpty { self.amateurDigital.ysfUplink = ul }
                if !rid.isEmpty { self.amateurDigital.ysfRadioId = rid }
                if hasGps {
                    self.amateurDigital.ysfHasGps = true
                    self.amateurDigital.ysfLatDeg = lat
                    self.amateurDigital.ysfLonDeg = lon
                }
                let changed = (!src.isEmpty && src != prevSrc) || (!dest.isEmpty && dest != prevDest) || (!dl.isEmpty && dl != prevDl) || fi == 0 || fi == 2
                if changed && (!src.isEmpty || !dest.isEmpty || fi == 0 || fi == 2) {
                    let kind = fi == 0 ? "HEADER" : (fi == 2 ? "EOT" : self.amateurDigital.ysfDtLabel)
                    let call = src.isEmpty ? "C4FM" : src
                    let detail = "DEST:\(dest.isEmpty ? "-" : dest) DL:\(dl.isEmpty ? "-" : dl) DG-ID:\(dgId)"
                    self.amateurDigitalEvents.insert(
                        DigitalVoiceEvent(protocolName: "C4FM", kind: kind, callsign: call, detail: detail),
                        at: 0
                    )
                    if self.amateurDigitalEvents.count > 200 {
                        self.amateurDigitalEvents.removeLast(self.amateurDigitalEvents.count - 200)
                    }
                }
            }
        }
        dcr_demod_set_callbacks(
            dcrDemod,
            { stereo, frames, ud in
                guard let stereo, let ud, frames > 0 else { return }
                let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
                guard b.mode == .dcr else { return }
                b.dataRecorder.feedStereoFloat32(stereo, frameCount: Int(frames))
                if b.monitorAudio {
                    b.onAudio?(stereo, Int(frames))
                }
            },
            { evPtr, ud in
                guard let evPtr, let ud else { return }
                let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
                let ev = evPtr.pointee
                let summary = withUnsafeBytes(of: ev.summary) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                let uc: Int? = (ev.user_code <= 511) ? Int(ev.user_code) : nil
                let callTypeLabel: String
                switch ev.call_type {
                case 1: callTypeLabel = "一斉・グループ"
                case 2: callTypeLabel = "個別"
                case 3: callTypeLabel = "データ"
                default: callTypeLabel = "-"
                }
                let model = DcrDecodedEvent(
                    freqHz: 0,
                    userCode: uc,
                    callTypeLabel: callTypeLabel,
                    isEncrypted: ev.cipher_type != 0,
                    srcId: ev.src_id,
                    dstId: ev.dst_id,
                    rssiDbfs: ev.rssi_dbfs,
                    summary: summary
                )
                b.onDcrEvent?(model)
            },
            Unmanaged.passUnretained(bridge).toOpaque()
        )
        bridge.onDcrEvent = { [weak self] ev in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let stamped = DcrDecodedEvent(
                    id: ev.id,
                    timestamp: ev.timestamp,
                    freqHz: self.dcrFreqHz,
                    userCode: ev.userCode,
                    callTypeLabel: ev.callTypeLabel,
                    isEncrypted: ev.isEncrypted,
                    srcId: ev.srcId,
                    dstId: ev.dstId,
                    rssiDbfs: ev.rssiDbfs,
                    summary: ev.summary
                )
                self.dcrEvents.insert(stamped, at: 0)
                if self.dcrEvents.count > 200 {
                    self.dcrEvents.removeLast(self.dcrEvents.count - 200)
                }
            }
        }
    }

    private func refreshMbeInfo() {
        let avail = mbe_loader_is_available()
        var pbuf = [CChar](repeating: 0, count: 512)
        var vbuf = [CChar](repeating: 0, count: 128)
        mbe_loader_get_info(&pbuf, pbuf.count, &vbuf, vbuf.count)
        amateurDigital.mbeAvailable = avail
        amateurDigital.mbePath = String(cString: pbuf)
        amateurDigital.mbeVersion = String(cString: vbuf)
        dcrState.mbeAvailable = avail
        dcrState.mbePath = String(cString: pbuf)
        dcrState.mbeVersion = String(cString: vbuf)
    }

    public func reloadMbeLibrary() {
        let ok = mbe_loader_reload()
        refreshMbeInfo()
        statusMessage = ok
            ? "libmbe を読み込みました (\(amateurDigital.mbeVersion))"
            : "libmbe.dylib が見つかりませんでした（データ復号のみ動作）"
    }

    public func clearAmateurDigitalLog() {
        amateurDigitalEvents = []
        amateurDigital.dvMyCall = ""
        amateurDigital.dvYourCall = ""
        amateurDigital.dvRpt1 = ""
        amateurDigital.dvRpt2 = ""
        amateurDigital.dvMessage = ""
        amateurDigital.dvHasGps = false
        amateurDigital.ysfSrc = ""
        amateurDigital.ysfDest = ""
        amateurDigital.ysfDownlink = ""
        amateurDigital.ysfUplink = ""
        amateurDigital.ysfRadioId = ""
        amateurDigital.ysfHasGps = false
        amateurDprsAcc.reset()
        dv_c4fm_demod_reset(dvC4fmDemod)
    }

    public func setMonitorAudio(_ enabled: Bool) {
        monitorAudioEnabled = enabled
        bridge.monitorAudio = enabled
        bridge.onAudio = onAudioSamples
    }

    public func start(mode: DataMode? = nil) {
        if let m = mode { selectedMode = m }
        stop()
        if selectedMode.section == .data || selectedMode == .aprs || selectedMode == .dprs || selectedMode == .ft8 {
            dataWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
            dataWaterfallImage = nil
            spectrum = Array(repeating: -90, count: 256)
        }

        let preferV4 = currentModeRequiresHF
        guard let grant = requestDevice?(preferV4) else {
            statusMessage = "RTL-SDR デバイスが利用できません"
            return
        }

        let rc = rtlsdr_src_open(sdrSource, Int32(grant.index))
        guard rc == 0 else {
            onDeviceReleased?(grant.index)
            statusMessage = "RTL-SDR #\(grant.index) オープン失敗 (code \(rc))"
            return
        }

        activeDeviceIndex = grant.index
        activeDeviceKey = grant.key
        activeDeviceLabel = grant.label
        activeDeviceIsBlogV4 = rtlsdr_src_is_blog_v4(sdrSource)

        let settings = grant.settings
        let rf = settings.rfProfile(forKey: grant.key)
        activeLoOffsetHz = Int64(settings.radioUpconverterOffsetHz)
        if rf.autoGain {
            rtlsdr_src_set_gain_auto(sdrSource, true)
        } else {
            rtlsdr_src_set_gain_tenth_db(sdrSource, Int32(rf.manualGainTenthDb))
        }
        rtlsdr_src_set_ppm(sdrSource, Int32(rf.ppmCorrection))
        if settings.biasTeeEnabled {
            rtlsdr_src_set_bias_tee(sdrSource, true)
        }

        bridge.mode = selectedMode
        bridge.cwRxMode = cwRxMode
        bridge.cwAutoDigital = cwAutoDigital
        bridge.monitorAudio = monitorAudioEnabled
        bridge.onAudio = onAudioSamples
        audioRecordingFormat = settings.radioRecordingFormat

        let sampleRate: UInt32
        switch selectedMode {
        case .adsb: sampleRate = 2_000_000
        case .vdl2: sampleRate = 1_050_000
        default: sampleRate = 2_048_000
        }
        rtlsdr_src_set_sample_rate(sdrSource, sampleRate)

        let tuneOk = configureAndTune(mode: selectedMode, settings: settings)
        guard tuneOk else {
            stop()
            return
        }

        appliedAutoGain = rf.autoGain
        appliedManualGain = rf.manualGainTenthDb
        appliedPpm = rf.ppmCorrection
        appliedBiasTee = settings.biasTeeEnabled
        var gains = [Int32](repeating: 0, count: 64)
        let gCount = Int(rtlsdr_src_get_gains(sdrSource, &gains, 64))
        if gCount > 0, let mx = gains.prefix(gCount).max(), mx > 0 {
            activeTunerMaxGainTenthDb = Int(mx)
        } else {
            activeTunerMaxGainTenthDb = 496
        }
        refreshEffectiveGain()

        let ptr = Unmanaged.passUnretained(bridge).toOpaque()
        rtlsdr_src_start(sdrSource, { buf, len, ud in
            guard let buf, let ud else { return }
            let b = Unmanaged<DataCallbackBridge>.fromOpaque(ud).takeUnretainedValue()
            switch b.mode {
            case .adsb:
                adsb_demod_feed_iq_u8(b.adsbDemod, buf, len)
            case .ais:
                ais_demod_feed_iq_u8(b.aisDemod, buf, len)
            case .acars:
                acars_demod_feed_iq_u8(b.acarsDemod, buf, len)
            case .vdl2:
                vdl2_demod_feed_iq_u8(b.vdl2Demod, buf, len)
            case .aprs:
                aprs_demod_feed_iq_u8(b.aprsDemod, buf, len)
            case .dprs:
                dprs_demod_feed_iq_u8(b.dprsDemod, buf, len)
            case .sonde:
                sonde_demod_feed_iq_u8(b.sondeDemod, buf, len)
            case .meteor:
                meteor_demod_feed_iq_u8(b.meteorDemod, buf, len)
            case .ism:
                ism_demod_feed_iq_u8(b.ismDemod, buf, len)
            case .scanner:
                pano_scanner_feed_iq_u8(b.panoScanner, buf, len)
            case .wefax, .navtex, .ft8, .cw, .sstv, .wspr, .rtty,
                 .airband, .tokusho, .marine, .lcr, .dcr, .policeDigital, .fireDigital, .railDigital, .railAnalog:
                radio_demod_feed_iq_u8(b.usbDemod, buf, len)
                if b.mode == .cw && (b.cwRxMode == .dv || b.cwRxMode == .c4fm || (b.cwAutoDigital && b.cwRxMode == .nfm)) {
                    dv_c4fm_demod_feed_iq_u8(b.dvC4fmDemod, buf, len)
                } else if b.mode == .dcr {
                    dcr_demod_feed_iq_u8(b.dcrDemod, buf, len)
                }
            }
        }, ptr)

        isRunning = true
        statusMessage = "\(selectedMode.displayName) 受信中 (SDR #\(grant.index))"
        startPollTimer()
    }

    private func configureAndTune(mode: DataMode, settings: ReceiverSettings) -> Bool {
        let loOffset = settings.radioUpconverterOffsetHz
        switch mode {
        case .adsb:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            adsb_demod_reset(adsbDemod)
            return rtlsdr_src_tune_freq(sdrSource, 1_090_000_000) == 0

        case .ais:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            ais_demod_reset(aisDemod)
            ais_demod_configure(aisDemod, 2_048_000.0, 225_000.0, 275_000.0)
            return rtlsdr_src_tune_freq(sdrSource, 161_750_000) == 0

        case .acars:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            acars_demod_reset(acarsDemod)
            var freqs = acarsRegion.freqsHz
            let center = acarsRegion.centerFreqHz
            acars_demod_configure(acarsDemod, 2_048_000.0, center, &freqs, Int32(freqs.count))
            return rtlsdr_src_tune_freq(sdrSource, center) == 0

        case .vdl2:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            vdl2_demod_reset(vdl2Demod)
            var freqs = vdl2Region.freqsHz
            let center = vdl2Region.centerFreqHz
            vdl2_demod_configure(vdl2Demod, 1_050_000.0, center, &freqs, Int32(freqs.count))
            return rtlsdr_src_tune_freq(sdrSource, center) == 0

        case .aprs:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            aprs_demod_reset(aprsDemod)
            let center: UInt32
            let f1200: UInt32
            let en1200: Bool
            let f9600: UInt32
            let en9600: Bool
            switch aprsMode {
            case .dual2m:
                center = 144_420_000
                f1200 = 144_660_000
                en1200 = true
                f9600 = 144_640_000
                en9600 = true
            case .afsk1200Only:
                center = aprsFreqHz > 250_000 ? aprsFreqHz - 250_000 : aprsFreqHz
                f1200 = aprsFreqHz
                en1200 = true
                f9600 = aprsFreqHz
                en9600 = false
            case .fsk9600Only:
                center = aprsFreqHz > 250_000 ? aprsFreqHz - 250_000 : aprsFreqHz
                f1200 = aprsFreqHz
                en1200 = false
                f9600 = aprsFreqHz
                en9600 = true
            }
            aprs_demod_configure(aprsDemod, 2_048_000.0, center, f1200, en1200, f9600, en9600)
            return rtlsdr_src_tune_freq(sdrSource, center) == 0

        case .dprs:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            dprs_demod_reset(dprsDemod)
            dprsAcc.reset()
            dprs_demod_configure(dprsDemod, 2_048_000.0, 250_000.0)
            return rtlsdr_src_tune_freq(sdrSource, dprsFreqHz - 250_000) == 0

        case .sonde:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            sonde_demod_reset(sondeDemod)
            sonde_demod_configure(sondeDemod, 2_048_000.0, 250_000.0)
            return rtlsdr_src_tune_freq(sdrSource, sondeFreqHz - 250_000) == 0

        case .meteor:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            meteor_demod_reset(meteorDemod)
            meteor_demod_configure(meteorDemod, 2_048_000.0, 250_000.0, false)
            return rtlsdr_src_tune_freq(sdrSource, meteorFreqHz - 250_000) == 0

        case .wefax:
            let target = wefaxFreqHz > 1900 ? (wefaxFreqHz - 1900) : wefaxFreqHz
            let needsDirect = !activeDeviceIsBlogV4 && (target < 22_000_000) && (loOffset == 0)
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(needsDirect ? settings.radioDirectSamplingMode : 0))
            let ifHz: Double = 250_000.0
            radio_demod_reset(usbDemod)
            radio_demod_set_squelch(usbDemod, -120.0)
            radio_demod_set_linear_agc(usbDemod, false)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, RADIO_MOD_USB, false, 3000.0)
            wefax_demod_configure(wefaxDemod, 120, 576, wefaxSlantPpm, Int32(wefaxPhaseOffsetPx))
            let tuneHz = UInt32(max(100_000, Int64(target) + Int64(loOffset) - Int64(ifHz)))
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .navtex:
            let target = navtexFreqHz > 1700 ? (navtexFreqHz - 1700) : navtexFreqHz
            let needsDirect = !activeDeviceIsBlogV4 && (target < 22_000_000) && (loOffset == 0)
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(needsDirect ? settings.radioDirectSamplingMode : 0))
            let ifHz: Double = (target < 1_000_000 && loOffset == 0) ? -250_000.0 : 250_000.0
            radio_demod_reset(usbDemod)
            radio_demod_set_squelch(usbDemod, -120.0)
            radio_demod_set_linear_agc(usbDemod, false)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, RADIO_MOD_USB, false, 3000.0)
            navtex_demod_configure(navtexDemod, 1700.0, 85.0, navtexInvert, navtexJapanese)
            navtexAcc.setJapanese(navtexJapanese)
            let tuneHz = UInt32(max(100_000, Int64(target) + Int64(loOffset) - Int64(ifHz)))
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .ft8:
            let target = ft8FreqHz
            let needsDirect = !activeDeviceIsBlogV4 && (target < 22_000_000) && (loOffset == 0)
            let directMode = needsDirect ? settings.radioDirectSamplingMode : 0
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(directMode))
            let ifHz: Double = 250_000.0
            radio_demod_reset(usbDemod)
            radio_demod_set_squelch(usbDemod, -120.0)
            radio_demod_set_linear_agc(usbDemod, true)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, RADIO_MOD_USB, false, 3000.0)
            ft8_demod_reset(ft8Demod)
            let tuneHz = UInt32(max(100_000, Int64(target) + Int64(loOffset) - Int64(ifHz)))
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .cw:
            // Dial USB below carrier by cwToneHz only in CW (USB) decode mode
            let offset: UInt32 = (cwRxMode == .cwUsb) ? UInt32(max(0, cwToneHz.rounded())) : 0
            let target = cwFreqHz > offset ? (cwFreqHz - offset) : cwFreqHz
            let needsDirect = !activeDeviceIsBlogV4 && (target < 22_000_000) && (loOffset == 0)
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(needsDirect ? settings.radioDirectSamplingMode : 0))
            let ifHz: Double = 250_000.0
            radio_demod_reset(usbDemod)
            radio_demod_set_squelch(usbDemod, cwSquelchDbfs <= -99 ? -120.0 : cwSquelchDbfs)
            radio_demod_set_linear_agc(usbDemod, false)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, radioModulation(for: cwRxMode), false, cwRxMode.defaultBandwidthHz)
            cw_demod_reset(cwDemod)
            cw_demod_configure(cwDemod, cwToneHz, cwBandwidthHz, cwAutoTrack, cwJapaneseWabun, 0)
            configureDvC4fmForCurrentMode(ifHz: ifHz)
            let tuneHz = UInt32(max(100_000, Int64(target) + Int64(loOffset) - Int64(ifHz)))
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .airband, .tokusho, .marine, .lcr, .dcr, .policeDigital, .fireDigital, .railDigital, .railAnalog:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            let freq = currentUtilFreqHz
            let mod = currentUtilMod
            let ifHz: Double = 250_000.0
            radio_demod_reset(usbDemod)
            let sqEff: Float = (mode == .dcr || mode.isDigitalMonitorOnly) ? -120.0 : (utilSquelchDbfs <= -99 ? -120.0 : utilSquelchDbfs)
            radio_demod_set_squelch(usbDemod, sqEff)
            radio_demod_set_linear_agc(usbDemod, false)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, radioModulation(for: mod), false, mod == .am ? 8_000.0 : 12_500.0)
            if mode == .dcr {
                dcr_demod_reset(dcrDemod)
                dcr_demod_configure(dcrDemod, 2_048_000.0, ifHz)
            }
            let tuneHz = freq > 250_000 ? (freq - 250_000) : freq
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .sstv:
            let target = sstvFreqHz
            let needsDirect = !activeDeviceIsBlogV4 && (target < 22_000_000) && (loOffset == 0)
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(needsDirect ? settings.radioDirectSamplingMode : 0))
            let ifHz: Double = 250_000.0
            let mod: RadioModulation = (sstvRxMod == .lsb) ? RADIO_MOD_LSB : ((sstvRxMod == .usb) ? RADIO_MOD_USB : RADIO_MOD_NFM)
            let bw: Float = (sstvRxMod == .nfm) ? 12_500.0 : 3_200.0
            radio_demod_reset(usbDemod)
            radio_demod_set_squelch(usbDemod, -120.0)
            radio_demod_set_linear_agc(usbDemod, false)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, mod, false, bw)
            sstv_demod_reset(sstvDemod)
            sstv_demod_configure(sstvDemod, Int32(sstvFormat.rawValue), sstvSlantPpm)
            let tuneHz = UInt32(max(100_000, Int64(target) + Int64(loOffset) - Int64(ifHz)))
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .wspr:
            let target = wsprFreqHz
            let needsDirect = !activeDeviceIsBlogV4 && (target < 22_000_000) && (loOffset == 0)
            let directMode = needsDirect ? settings.radioDirectSamplingMode : 0
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(directMode))
            let ifHz: Double = 250_000.0
            radio_demod_reset(usbDemod)
            radio_demod_set_squelch(usbDemod, -120.0)
            radio_demod_set_linear_agc(usbDemod, true)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, RADIO_MOD_USB, false, 3_000.0)
            wspr_demod_reset(wsprDemod)
            let tuneHz = UInt32(max(100_000, Int64(target) + Int64(loOffset) - Int64(ifHz)))
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .rtty:
            let target = rttyFreqHz
            let needsDirect = !activeDeviceIsBlogV4 && (target < 22_000_000) && (loOffset == 0)
            let directMode = needsDirect ? settings.radioDirectSamplingMode : 0
            rtlsdr_src_set_direct_sampling(sdrSource, Int32(directMode))
            let ifHz: Double = 250_000.0
            radio_demod_reset(usbDemod)
            radio_demod_set_squelch(usbDemod, -120.0)
            radio_demod_set_linear_agc(usbDemod, true)
            radio_demod_configure(usbDemod, 2_048_000.0, ifHz, RADIO_MOD_USB, false, 3_000.0)
            rtty_psk_demod_configure(rttyPskDemod, Int32(rttySubMode.rawValue), rttyCenterHz, rttyBaud, rttyShiftHz, rttyInvert, rttyUsos, pskAfc)
            let tuneHz = UInt32(max(100_000, Int64(target) + Int64(loOffset) - Int64(ifHz)))
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .ism:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            let ifHz: Double = 250_000.0
            ism_demod_reset(ismDemod)
            ism_demod_configure(ismDemod, 2_048_000.0, ifHz, ismFreqHz)
            let tuneHz = ismFreqHz > 250_000 ? (ismFreqHz - 250_000) : ismFreqHz
            return rtlsdr_src_tune_freq(sdrSource, tuneHz) == 0

        case .scanner:
            rtlsdr_src_set_direct_sampling(sdrSource, 0)
            panoWfPixels = Array(repeating: 0, count: panoWfWidth * panoWfHeight * 3)
            panoWaterfallImage = nil
            pano_scanner_configure(panoScanner, panoStartHz, panoEndHz, 2_048_000.0, panoThresholdDb)
            var st = PanoStatus()
            pano_scanner_get_status(panoScanner, &st)
            panoCurrentHopHz = st.current_hop_hz
            let r = rtlsdr_src_tune_freq(sdrSource, st.current_hop_hz)
            if r == 0 {
                pano_scanner_confirm_retune(panoScanner, st.current_hop_hz)
            }
            return r == 0
        }
    }

    private func configureDvC4fmForCurrentMode(ifHz: Double = 250_000.0) {
        let m: DvC4fmMode
        switch cwRxMode {
        case .dv: m = DV_C4FM_MODE_DV
        case .c4fm: m = DV_C4FM_MODE_C4FM
        default: m = DV_C4FM_MODE_AUTO
        }
        amateurDprsAcc.reset()
        dv_c4fm_demod_configure(dvC4fmDemod, 2_048_000.0, ifHz, m)
    }

    private func radioModulation(for mode: CwRxMode) -> RadioModulation {
        switch mode {
        case .cwUsb, .usb: return RADIO_MOD_USB
        case .lsb: return RADIO_MOD_LSB
        case .am: return RADIO_MOD_AM
        case .nfm, .c4fm, .dv: return RADIO_MOD_NFM
        case .wfm: return RADIO_MOD_WFM
        }
    }

    public func stop() {
        stopUtilScan()
        stopAudioRecording()
        pollTimer?.invalidate()
        pollTimer = nil
        let releasedIdx = activeDeviceIndex
        rtlsdr_src_close(sdrSource)
        activeDeviceIndex = nil
        activeDeviceKey = ""
        activeDeviceLabel = ""
        activeDeviceIsBlogV4 = false
        activeEffectiveGainTenthDb = nil
        activeTunerMaxGainTenthDb = 496
        appliedAutoGain = nil
        appliedManualGain = nil
        appliedPpm = nil
        appliedBiasTee = nil
        isRunning = false
        if let releasedIdx {
            onDeviceReleased?(releasedIdx)
        }
        statusMessage = "停止中"
    }

    public func toggleAudioRecording(format: RadioAudioFormat? = nil) {
        if isAudioRecording {
            stopAudioRecording()
            return
        }
        guard isRunning, supportsAudioFeatures(for: selectedMode) else { return }
        let fmt = format ?? audioRecordingFormat
        audioRecordingFormat = fmt
        let freqHz: UInt32
        switch selectedMode {
        case .cw: freqHz = cwFreqHz
        case .ft8: freqHz = ft8FreqHz
        case .wefax: freqHz = wefaxFreqHz
        case .navtex: freqHz = navtexFreqHz
        case .aprs: freqHz = aprsFreqHz
        case .airband: freqHz = airbandFreqHz
        case .tokusho: freqHz = tokushoFreqHz
        case .marine: freqHz = marineFreqHz
        case .dcr: freqHz = dcrFreqHz
        case .railAnalog: freqHz = railAnalogFreqHz
        case .sstv: freqHz = sstvFreqHz
        case .wspr: freqHz = wsprFreqHz
        case .rtty: freqHz = rttyFreqHz
        default: freqHz = 0
        }
        let name = RadioRecorder.makeFilename(stationName: selectedMode.shortName, freqHz: freqHz, format: fmt)
        let dir = saveDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        do {
            try dataRecorder.start(outputURL: url, format: fmt)
            isAudioRecording = true
            audioRecordingBytes = 0
            statusMessage = "録音中: \(url.lastPathComponent)"
        } catch {
            statusMessage = "録音エラー: \(error.localizedDescription)"
        }
    }

    public func stopAudioRecording() {
        guard isAudioRecording else { return }
        if let url = dataRecorder.stop() {
            lastAudioRecordedURL = url
            lastSavedPath = url.path
            statusMessage = "録音完了: \(url.lastPathComponent)"
        }
        isAudioRecording = false
    }

    public func reloadCwBands() {
        cwBands = CwBandStore.load()
        statusMessage = "バンド設定を再読込しました (\(cwBands.count)件)"
    }

    public func resetCwBandsToDefault() {
        cwBands = CwBandStore.resetToDefaults()
        statusMessage = "バンド設定を初期値に戻しました (\(cwBands.count)件)"
    }

    public func selectCwBand(_ band: CwBandPreset) {
        let prevFreq = cwFreqHz
        cwFreqHz = band.freqHz
        cwRxMode = band.rxMode
        cwStepHz = band.defaultStepHz
        bridge.cwRxMode = band.rxMode
        if isRunning && selectedMode == .cw {
            let crossedHF = (prevFreq < 22_000_000) != (band.freqHz < 22_000_000)
            if crossedHF && !activeDeviceIsBlogV4 {
                start(mode: .cw)
            } else {
                radio_demod_configure(usbDemod, 2_048_000.0, 250_000.0, radioModulation(for: cwRxMode), false, cwRxMode.defaultBandwidthHz)
                radio_demod_set_squelch(usbDemod, cwSquelchDbfs <= -99 ? -120.0 : cwSquelchDbfs)
                configureDvC4fmForCurrentMode(ifHz: 250_000.0)
                retuneCwFrequency(band.freqHz)
            }
        }
    }

    public func retuneCwFrequency(_ freqHz: UInt32) {
        let clamped = max(100_000, min(1_700_000_000, freqHz))
        let prevFreq = cwFreqHz
        let deltaHz = Int64(clamped) - Int64(prevFreq)
        cwFreqHz = clamped
        guard isRunning && selectedMode == .cw else { return }
        let crossedHF = (prevFreq < 22_000_000) != (clamped < 22_000_000)
        if crossedHF && !activeDeviceIsBlogV4 && activeLoOffsetHz == 0 {
            start(mode: .cw)
            return
        }
        let offset: UInt32 = (cwRxMode == .cwUsb) ? UInt32(max(0, cwToneHz.rounded())) : 0
        let target = clamped > offset ? (clamped - offset) : clamped
        let tuneHz = UInt32(max(100_000, Int64(target) + activeLoOffsetHz - 250_000))
        _ = rtlsdr_src_tune_freq(sdrSource, tuneHz)
        radio_demod_clear_spectrum(usbDemod)
        dv_c4fm_demod_reset(dvC4fmDemod)
        shiftCwWaterfall(deltaHz: deltaHz)
    }

    private func shiftCwWaterfall(deltaHz: Int64) {
        guard rfDisplayMode.showsWaterfall, deltaHz != 0, cwWaterfallSpanHz > 0 else { return }
        let rowBytes = cwWfWidth * 3
        guard cwWfPixels.count == rowBytes * cwWfHeight else { return }
        let shiftPx = Int((-Double(deltaHz) / Double(cwWaterfallSpanHz) * Double(cwWfWidth)).rounded())
        guard shiftPx != 0 else { return }

        var next = [UInt8](repeating: 0, count: cwWfPixels.count)
        for y in 0..<cwWfHeight {
            let rowStart = y * rowBytes
            for x in 0..<cwWfWidth {
                let srcX = x - shiftPx
                let dstIdx = rowStart + x * 3
                if srcX >= 0 && srcX < cwWfWidth {
                    let srcIdx = rowStart + srcX * 3
                    next[dstIdx] = cwWfPixels[srcIdx]
                    next[dstIdx + 1] = cwWfPixels[srcIdx + 1]
                    next[dstIdx + 2] = cwWfPixels[srcIdx + 2]
                } else {
                    next[dstIdx] = 8
                    next[dstIdx + 1] = 16
                    next[dstIdx + 2] = 36
                }
            }
        }
        cwWfPixels = next
        cwWaterfallImage = makeRgbImage(bytes: cwWfPixels, width: cwWfWidth, height: cwWfHeight)
    }

    public func updateCwRxMode(_ mode: CwRxMode) {
        cwRxMode = mode
        bridge.cwRxMode = mode
        if isRunning && selectedMode == .cw {
            radio_demod_configure(usbDemod, 2_048_000.0, 250_000.0, radioModulation(for: mode), false, mode.defaultBandwidthHz)
            radio_demod_set_squelch(usbDemod, cwSquelchDbfs <= -99 ? -120.0 : cwSquelchDbfs)
            configureDvC4fmForCurrentMode(ifHz: 250_000.0)
            retuneCwFrequency(cwFreqHz)
        }
    }

    public func updateCwAutoDigital(_ enabled: Bool) {
        cwAutoDigital = enabled
        bridge.cwAutoDigital = enabled
        if isRunning && selectedMode == .cw {
            configureDvC4fmForCurrentMode(ifHz: 250_000.0)
        }
    }

    public func updateCwSquelch(_ dbfs: Float) {
        cwSquelchDbfs = dbfs
        let eff = (dbfs <= -99.0) ? -120.0 : dbfs
        radio_demod_set_squelch(usbDemod, eff)
    }

    // Live parameter tweaks
    public func updateAprsPreset(freqHz: UInt32, mode: AprsChannelMode) {
        aprsFreqHz = freqHz
        aprsMode = mode
        if isRunning && selectedMode == .aprs {
            start(mode: .aprs)
        }
    }

    public func updateDprsFreq(_ freqHz: UInt32) {
        dprsFreqHz = freqHz
        if isRunning && selectedMode == .dprs {
            start(mode: .dprs)
        }
    }

    public func updateFt8Freq(_ freqHz: UInt32) {
        ft8FreqHz = freqHz
        if isRunning && selectedMode == .ft8 {
            start(mode: .ft8)
        }
    }

    public func nudgeFt8Freq(deltaHz: Int) {
        let prev = ft8FreqHz
        let next = UInt32(max(500_000, min(1_700_000_000, Int64(prev) + Int64(deltaHz))))
        ft8FreqHz = next
        guard isRunning && selectedMode == .ft8 else { return }
        let prevHF = !activeDeviceIsBlogV4 && prev < 22_000_000 && activeLoOffsetHz == 0
        let nextHF = !activeDeviceIsBlogV4 && next < 22_000_000 && activeLoOffsetHz == 0
        if prevHF != nextHF {
            start(mode: .ft8)
            return
        }
        let tuneHz = UInt32(max(100_000, Int64(next) + activeLoOffsetHz - 250_000))
        _ = rtlsdr_src_tune_freq(sdrSource, tuneHz)
        radio_demod_clear_spectrum(usbDemod)
    }

    private func refreshEffectiveGain() {
        let g = Int(rtlsdr_src_get_effective_gain_tenth_db(sdrSource))
        activeEffectiveGainTenthDb = g >= 0 ? g : nil
    }

    public func applyLivePpm(_ ppm: Int) {
        guard isRunning else { return }
        rtlsdr_src_set_ppm(sdrSource, Int32(ppm))
        appliedPpm = ppm
        radio_demod_clear_spectrum(usbDemod)
    }

    public func updateFt8RfSpan(_ spanHz: Float) {
        ft8RfSpanHz = spanHz
        dataWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
        dataWaterfallImage = nil
    }

    public func applyLiveGain(auto: Bool, tenthDb: Int) {
        guard isRunning else { return }
        if auto {
            rtlsdr_src_set_gain_auto(sdrSource, true)
        } else {
            rtlsdr_src_set_gain_tenth_db(sdrSource, Int32(tenthDb))
        }
        appliedAutoGain = auto
        appliedManualGain = tenthDb
        refreshEffectiveGain()
    }

    public var currentRefFreqHz: UInt32 {
        switch selectedMode {
        case .adsb: return 1_090_000_000
        case .ais: return 162_000_000
        case .acars: return acarsRegion.displayCenterHz
        case .vdl2: return vdl2Region.displayCenterHz
        case .aprs: return aprsFreqHz
        case .dprs: return dprsFreqHz
        case .sonde: return sondeFreqHz
        case .meteor: return meteorFreqHz
        case .wefax: return wefaxFreqHz
        case .navtex: return navtexFreqHz
        case .ft8: return ft8FreqHz
        case .cw: return cwFreqHz
        case .sstv: return sstvFreqHz
        case .wspr: return wsprFreqHz
        case .rtty: return rttyFreqHz
        case .ism: return ismFreqHz
        case .scanner: return panoCurrentHopHz
        default: return currentUtilFreqHz
        }
    }

    public func applyLiveSettings(_ settings: ReceiverSettings) {
        guard isRunning else { return }
        let rf = settings.rfProfile(forKey: activeDeviceKey)
        if appliedAutoGain != rf.autoGain ||
            (!rf.autoGain && appliedManualGain != rf.manualGainTenthDb) {
            applyLiveGain(auto: rf.autoGain, tenthDb: rf.manualGainTenthDb)
        }
        if appliedPpm != rf.ppmCorrection {
            applyLivePpm(rf.ppmCorrection)
        }
        if appliedBiasTee != settings.biasTeeEnabled {
            rtlsdr_src_set_bias_tee(sdrSource, settings.biasTeeEnabled)
            appliedBiasTee = settings.biasTeeEnabled
        }
    }

    public func updateCwConfig(toneHz: Float? = nil, bandwidthHz: Float? = nil, autoTrack: Bool? = nil, japaneseWabun: Bool? = nil) {
        if let t = toneHz { cwToneHz = min(max(t, 250), 2400) }
        if let bw = bandwidthHz { cwBandwidthHz = bw }
        if let at = autoTrack { cwAutoTrack = at }
        if let jp = japaneseWabun { cwJapaneseWabun = jp }
        cw_demod_configure(cwDemod, cwToneHz, cwBandwidthHz, cwAutoTrack, cwJapaneseWabun, 0)
    }

    public func updateWefaxConfig(slantPpm: Float, phaseOffsetPx: Int) {
        wefaxSlantPpm = slantPpm
        wefaxPhaseOffsetPx = phaseOffsetPx
        wefax_demod_configure(wefaxDemod, 120, 576, slantPpm, Int32(phaseOffsetPx))
    }

    public func wefaxForceStart() { wefax_demod_force_start(wefaxDemod) }
    public func wefaxForceStop() { wefax_demod_force_stop(wefaxDemod) }

    public func updateNavtexConfig(invert: Bool, japanese: Bool) {
        navtexInvert = invert
        navtexJapanese = japanese
        navtex_demod_configure(navtexDemod, 1700.0, 85.0, invert, japanese)
        navtexAcc.setJapanese(japanese)
    }

    public func clearCurrentModeData() {
        switch selectedMode {
        case .adsb:
            adsbTable.removeAll()
            adsbAircraft = []
            adsb_demod_reset(adsbDemod)
        case .ais:
            aisTable.removeAll()
            aisVessels = []
            ais_demod_reset(aisDemod)
        case .acars:
            acarsTable.removeAll()
            acarsStacks = []
            acarsMessages = []
            acarsCount = 0
            acarsCrcFailures = 0
            acarsChanCounts = [0, 0, 0, 0]
            acars_demod_reset(acarsDemod)
        case .vdl2:
            vdl2Messages = []
            vdl2FramesOk = 0
            vdl2AcarsCount = 0
            vdl2CrcFailures = 0
            vdl2RsCorrected = 0
            vdl2ChanCounts = [0, 0, 0, 0]
            vdl2_demod_reset(vdl2Demod)
        case .aprs:
            aprsTable.removeAll()
            aprsStations = []
            aprsPackets = []
            aprs_demod_reset(aprsDemod)
        case .dprs:
            dprsTable.removeAll()
            dprsStations = []
            dprsEvents = []
            dprsActiveHeader = nil
            dprsAcc.reset()
            dprs_demod_reset(dprsDemod)
        case .sonde:
            sondeTable.removeAll()
            sondeReadings = []
            sonde_demod_reset(sondeDemod)
        case .meteor:
            meteorPixels.removeAll()
            meteorImage = nil
            meteor_demod_reset(meteorDemod)
        case .wefax:
            wefaxPixels.removeAll()
            wefaxImage = nil
            wefax_demod_reset(wefaxDemod)
        case .navtex:
            navtexAcc.reset(isJapanese: navtexJapanese)
            navtexLiveText = ""
            navtexMessages = []
            navtex_demod_reset(navtexDemod)
        case .ft8:
            ft8Messages = []
            ft8WfPixels = Array(repeating: 0, count: ft8WfWidth * ft8WfHeight * 3)
            ft8WaterfallImage = nil
            ft8WfFloorDb = -55.0
            ft8_demod_reset(ft8Demod)
        case .cw:
            cwLiveText = ""
            cwWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
            cwWaterfallImage = nil
            cw_demod_reset(cwDemod)
        case .airband, .tokusho, .marine, .lcr, .dcr, .policeDigital, .fireDigital, .railDigital, .railAnalog:
            clearUtilWaterfall()
            if selectedMode == .dcr { clearDcrLog() }
        case .sstv:
            clearSstvImage()
        case .wspr:
            wsprSpots = []
            clearWsprWaterfall()
        case .rtty:
            clearRttyLog()
        case .ism:
            ismReadings = []
            ismBurstsDetected = 0
            ismPacketsDecoded = 0
            ism_demod_reset(ismDemod)
        case .scanner:
            clearPanorama()
        }
    }

    public func clearSstvImage() {
        sstvPixels.removeAll()
        sstvImgWidth = 0
        sstvImgHeight = 0
        sstvDirty = false
        sstvImage = nil
        sstv_demod_reset(sstvDemod)
    }

    public func updateSstvConfig(format: SstvFormat, slantPpm: Float) {
        sstvFormat = format
        sstvSlantPpm = slantPpm
        sstv_demod_configure(sstvDemod, Int32(format.rawValue), slantPpm)
    }

    public func sstvForceStart() {
        let m: SstvFormat = (sstvFormat == .auto) ? .martinM1 : sstvFormat
        sstv_demod_force_start(sstvDemod, Int32(m.rawValue))
    }

    public func sstvForceStop() {
        sstv_demod_force_stop(sstvDemod)
    }

    public func clearWsprWaterfall() {
        wsprWfPixels = Array(repeating: 0, count: wsprWfWidth * wsprWfHeight * 3)
        wsprWaterfallImage = nil
    }

    public func wsprForceDecodeNow() {
        wspr_demod_force_decode_now(wsprDemod, Date().timeIntervalSince1970)
    }

    public func updateRttyPskConfig() {
        rtty_psk_demod_configure(rttyPskDemod, Int32(rttySubMode.rawValue), rttyCenterHz, rttyBaud, rttyShiftHz, rttyInvert, rttyUsos, pskAfc)
    }

    public func clearRttyLog() {
        rttyLiveText = ""
        rtty_psk_demod_reset(rttyPskDemod)
    }

    public func applyPanoramaRange(startHz: UInt32, endHz: UInt32, thresholdDb: Float) {
        let s = max(24_000_000, min(1_700_000_000, startHz))
        let e = max(s + 1_600_000, min(1_760_000_000, endHz))
        panoStartHz = s
        panoEndHz = e
        panoThresholdDb = thresholdDb
        if isRunning && selectedMode == .scanner {
            panoWfPixels = Array(repeating: 0, count: panoWfWidth * panoWfHeight * 3)
            panoWaterfallImage = nil
            pano_scanner_configure(panoScanner, s, e, 2_048_000.0, thresholdDb)
            var st = PanoStatus()
            pano_scanner_get_status(panoScanner, &st)
            panoCurrentHopHz = st.current_hop_hz
            _ = rtlsdr_src_tune_freq(sdrSource, st.current_hop_hz)
            pano_scanner_confirm_retune(panoScanner, st.current_hop_hz)
        }
    }

    public func clearPanorama() {
        panoWfPixels = Array(repeating: 0, count: panoWfWidth * panoWfHeight * 3)
        panoWaterfallImage = nil
        panoPeaks = []
        panoPeakBins = Array(repeating: -90, count: panoWfWidth)
        panoLiveBins = Array(repeating: -90, count: panoWfWidth)
        pano_scanner_reset(panoScanner)
    }

    public func jumpFromScannerToListen(freqHz: UInt32) -> DataSection {
        stop()
        if (freqHz >= 118_000_000 && freqHz <= 137_000_000) || (freqHz >= 225_000_000 && freqHz <= 400_000_000) {
            selectedMode = .airband
            airbandFreqHz = freqHz
            airbandMod = (freqHz < 137_000_000) ? .am : .nfm
            start(mode: .airband)
            return .other
        }
        if (freqHz >= 421_000_000 && freqHz <= 423_000_000) || (freqHz >= 440_000_000 && freqHz <= 441_000_000) {
            selectedMode = .tokusho
            tokushoFreqHz = freqHz
            start(mode: .tokusho)
            return .other
        }
        if freqHz >= 156_000_000 && freqHz <= 163_000_000 {
            selectedMode = .marine
            marineFreqHz = freqHz
            start(mode: .marine)
            return .other
        }
        selectedMode = .cw
        cwRxMode = (freqHz >= 76_000_000 && freqHz <= 95_000_000) ? .wfm : .nfm
        cwFreqHz = freqHz
        start(mode: .cw)
        return .amateur
    }

    public func saveSstvPNG() {
        guard let img = sstvImage else { return }
        saveCGImagePNG(img, prefix: "SSTV")
    }

    public func saveWsprWaterfallPNG() {
        guard let img = wsprWaterfallImage else { return }
        saveCGImagePNG(img, prefix: "WSPR_WF")
    }

    public func saveWsprText() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        df.timeZone = TimeZone(secondsFromGMT: 0)
        let lines = wsprSpots.reversed().map { sp in
            String(format: "%@ %+5.1f %+4.1f %6.1f %@ %@ %ddBm", df.string(from: sp.timestamp), sp.snrDb, sp.dtSec, sp.freqHz, sp.callsign, sp.grid, sp.powerDbm)
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "WSPR")
    }

    public func saveRttyPskText() {
        saveTextFile(rttyLiveText, prefix: rttySubMode == .bpsk31 ? "PSK31" : "RTTY")
    }

    public func saveIsmText() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let lines = ismReadings.reversed().map { r in
            String(format: "[%@] %.3fMHz %@ ID:%@ Ch:%d %@ RAW:%@ %.1fdB", df.string(from: r.timestamp), Double(r.freqHz) / 1_000_000.0, r.protocolName, r.deviceId, r.channel, r.stateText, r.rawHex, r.rssiDbfs)
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "ISM")
    }

    public func savePanoWaterfallPNG() {
        guard let img = panoWaterfallImage else { return }
        saveCGImagePNG(img, prefix: "PANORAMA_WF")
    }

    public func savePanoPeaksText() {
        let lines = panoPeaks.map { p in
            String(format: "%.3f MHz  now=%.1fdB  peak=%.1fdB  hits=%u", Double(p.freqHz) / 1_000_000.0, p.powerDb, p.peakDb, p.hits)
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "PANORAMA_PEAKS")
    }

    public func clearCwWaterfall() {
        cwWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
        cwWaterfallImage = nil
        radio_demod_clear_spectrum(usbDemod)
    }

    public func clearCwLog() {
        cwLiveText = ""
        cw_demod_reset(cwDemod)
    }

    public func clearFt8Waterfall() {
        ft8WfPixels = Array(repeating: 0, count: ft8WfWidth * ft8WfHeight * 3)
        ft8WaterfallImage = nil
        ft8WfFloorDb = -55.0
    }

    public func clearFt8Log() {
        ft8Messages = []
    }

    public func clearAprsLog() {
        aprsPackets = []
    }

    public func clearDprsLog() {
        dprsEvents = []
    }

    public func clearNavtexLog() {
        navtexAcc.reset(isJapanese: navtexJapanese)
        navtexLiveText = ""
        navtexMessages = []
        navtex_demod_reset(navtexDemod)
    }

    // MARK: - Utility Modes (エアバンド / 特小 / マリン VHF)

    public func clearUtilWaterfall() {
        utilWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
        utilWaterfallImage = nil
        radio_demod_clear_spectrum(usbDemod)
    }

    public func clearDataWaterfall() {
        dataWfPixels = Array(repeating: 0, count: cwWfWidth * cwWfHeight * 3)
        dataWaterfallImage = nil
        spectrum = Array(repeating: -90, count: 256)
        if selectedMode == .wefax || selectedMode == .navtex {
            radio_demod_clear_spectrum(usbDemod)
        }
    }

    public func saveDataWaterfallPNG() {
        guard let img = dataWaterfallImage else { return }
        saveCGImagePNG(img, prefix: "\(selectedMode.rawValue.uppercased())_WF")
    }

    public func retuneUtilFrequency(_ freqHz: UInt32, mod: CwRxMode? = nil, stopScan: Bool = true) {
        if stopScan && utilScanActive {
            stopUtilScan()
        }
        let clamped = max(100_000, min(1_700_000_000, freqHz))
        let prevFreq = currentUtilFreqHz
        let prevMod = currentUtilMod
        let effectiveMod: CwRxMode
        switch selectedMode {
        case .tokusho:
            tokushoFreqHz = clamped
            effectiveMod = .nfm
        case .marine:
            marineFreqHz = clamped
            effectiveMod = .nfm
        case .lcr:
            lcrFreqHz = clamped
            effectiveMod = .nfm
        case .dcr:
            dcrFreqHz = clamped
            effectiveMod = .nfm
        case .policeDigital:
            policeDigitalFreqHz = clamped
            effectiveMod = .nfm
        case .fireDigital:
            fireDigitalFreqHz = clamped
            effectiveMod = .nfm
        case .railDigital:
            railDigitalFreqHz = clamped
            effectiveMod = .nfm
        case .railAnalog:
            railAnalogFreqHz = clamped
            effectiveMod = .nfm
        default:
            airbandFreqHz = clamped
            if let m = mod { airbandMod = (m == .nfm) ? .nfm : .am }
            effectiveMod = airbandMod
        }
        guard isRunning && selectedMode.isUtilRadio else { return }
        if selectedMode == .dcr {
            dcr_demod_reset(dcrDemod)
        }
        if effectiveMod != prevMod {
            radio_demod_configure(usbDemod, 2_048_000.0, 250_000.0, radioModulation(for: effectiveMod), false, effectiveMod == .am ? 8_000.0 : 12_500.0)
            let sqEff: Float = (selectedMode == .dcr || selectedMode.isDigitalMonitorOnly) ? -120.0 : (utilSquelchDbfs <= -99 ? -120.0 : utilSquelchDbfs)
            radio_demod_set_squelch(usbDemod, sqEff)
        }
        let tuneHz = clamped > 250_000 ? (clamped - 250_000) : clamped
        _ = rtlsdr_src_tune_freq(sdrSource, tuneHz)
        radio_demod_clear_spectrum(usbDemod)
        shiftUtilWaterfall(deltaHz: Int64(clamped) - Int64(prevFreq))
    }

    private func shiftUtilWaterfall(deltaHz: Int64) {
        guard rfDisplayMode.showsWaterfall, deltaHz != 0, utilWaterfallSpanHz > 0 else { return }
        let rowBytes = cwWfWidth * 3
        guard utilWfPixels.count == rowBytes * cwWfHeight else { return }
        let shiftPx = Int((-Double(deltaHz) / Double(utilWaterfallSpanHz) * Double(cwWfWidth)).rounded())
        guard shiftPx != 0 else { return }
        var next = [UInt8](repeating: 0, count: utilWfPixels.count)
        for y in 0..<cwWfHeight {
            let rowStart = y * rowBytes
            for x in 0..<cwWfWidth {
                let srcX = x - shiftPx
                let dstIdx = rowStart + x * 3
                if srcX >= 0 && srcX < cwWfWidth {
                    let srcIdx = rowStart + srcX * 3
                    next[dstIdx] = utilWfPixels[srcIdx]
                    next[dstIdx + 1] = utilWfPixels[srcIdx + 1]
                    next[dstIdx + 2] = utilWfPixels[srcIdx + 2]
                } else {
                    next[dstIdx] = 8
                    next[dstIdx + 1] = 16
                    next[dstIdx + 2] = 36
                }
            }
        }
        utilWfPixels = next
        utilWaterfallImage = makeRgbImage(bytes: utilWfPixels, width: cwWfWidth, height: cwWfHeight)
    }

    public func updateUtilSquelch(_ dbfs: Float) {
        utilSquelchDbfs = dbfs
        let eff = (dbfs <= -99.0) ? -120.0 : dbfs
        radio_demod_set_squelch(usbDemod, eff)
    }

    public func reloadAirbandPresets() {
        airbandPresets = AirbandPresetStore.load()
        statusMessage = "エアバンド設定を再読込しました (\(airbandPresets.count)件)"
    }

    public func resetAirbandPresetsToDefault() {
        airbandPresets = AirbandPresetStore.resetToDefaults()
        statusMessage = "エアバンド設定を初期値に戻しました (\(airbandPresets.count)件)"
    }

    public func addAirbandPreset(_ preset: AirbandChannelPreset) {
        airbandPresets.append(preset)
        AirbandPresetStore.save(airbandPresets)
        statusMessage = "メモリー追加: \(preset.airport) \(preset.role)"
    }

    public func removeAirbandPreset(id: String) {
        airbandPresets.removeAll { $0.id == id }
        AirbandPresetStore.save(airbandPresets)
    }

    public func startUtilScan(channels: [(label: String, freqHz: UInt32, mod: CwRxMode)]) {
        guard !channels.isEmpty else { return }
        let first = channels[0]
        if !isRunning {
            switch selectedMode {
            case .tokusho: tokushoFreqHz = first.freqHz
            case .marine: marineFreqHz = first.freqHz
            case .lcr: lcrFreqHz = first.freqHz
            case .dcr: dcrFreqHz = first.freqHz
            case .policeDigital: policeDigitalFreqHz = first.freqHz
            case .fireDigital: fireDigitalFreqHz = first.freqHz
            case .railDigital: railDigitalFreqHz = first.freqHz
            case .railAnalog: railAnalogFreqHz = first.freqHz
            default:
                airbandFreqHz = first.freqHz
                airbandMod = (first.mod == .nfm) ? .nfm : .am
            }
            start(mode: selectedMode)
            guard isRunning else { return }
        } else {
            retuneUtilFrequency(first.freqHz, mod: first.mod, stopScan: false)
        }
        utilScanQueue = channels
        utilScanIndex = 0
        utilScanDwellTicks = 0
        utilScanHangTicks = 0
        utilScanActive = true
        utilScanLabel = first.label
        statusMessage = "スキャン中: \(first.label)"
    }

    public func stopUtilScan() {
        guard utilScanActive else { return }
        utilScanActive = false
        utilScanQueue = []
        utilScanLabel = ""
        utilScanDwellTicks = 0
        utilScanHangTicks = 0
        if isRunning {
            statusMessage = "\(selectedMode.displayName) 受信中"
        }
    }

    private func advanceUtilScanIfNeeded() {
        guard utilScanActive, !utilScanQueue.isEmpty else { return }
        if utilSquelchOpen {
            utilScanHangTicks = 8 // hold ~2.0s after carrier drops
            utilScanDwellTicks = 0
            statusMessage = "スキャン停止中 (信号検出): \(utilScanLabel)"
            return
        }
        if utilScanHangTicks > 0 {
            utilScanHangTicks -= 1
            return
        }
        utilScanDwellTicks += 1
        if utilScanDwellTicks < 2 { // ~0.5s dwell per channel
            return
        }
        utilScanDwellTicks = 0
        utilScanIndex = (utilScanIndex + 1) % utilScanQueue.count
        let next = utilScanQueue[utilScanIndex]
        utilScanLabel = next.label
        retuneUtilFrequency(next.freqHz, mod: next.mod, stopScan: false)
        statusMessage = "スキャン中: \(next.label)"
    }

    public func saveWefaxPNG() {
        guard let img = wefaxImage else { return }
        saveCGImagePNG(img, prefix: "WEFAX_JMH")
    }

    public func saveMeteorPNG() {
        guard let img = meteorImage else { return }
        saveCGImagePNG(img, prefix: "METEOR_M")
    }

    public func saveNavtexText() {
        saveTextFile(navtexLiveText, prefix: "NAVTEX")
    }

    public func updateAcarsRegion(_ region: AcarsRegion) {
        acarsRegion = region
        acarsCount = 0
        acarsCrcFailures = 0
        acarsChanCounts = [0, 0, 0, 0]
        if isRunning && selectedMode == .acars {
            start(mode: .acars)
        }
    }

    public func updateVdl2Region(_ region: Vdl2Region) {
        vdl2Region = region
        vdl2FramesOk = 0
        vdl2CrcFailures = 0
        vdl2RsCorrected = 0
        vdl2ChanCounts = [0, 0, 0, 0]
        if isRunning && selectedMode == .vdl2 {
            start(mode: .vdl2)
        }
    }

    public func saveAcarsText() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let lines = acarsMessages.reversed().map { m in
            let ident = AviationLookup.resolveAcars(registration: m.registration, flightNumber: m.flightNumber, label: m.label)
            let tag = ident.tooltipText.isEmpty ? "" : " [\(ident.tooltipText)]"
            return "[\(df.string(from: m.timestamp))] \(m.freqMHzString) \(m.registration) \(m.flightNumber)\(tag) [\(m.label) \(m.labelDescription)] \(m.text)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "ACARS")
    }

    public func saveVdl2Text() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let lines = vdl2Messages.reversed().map { m in
            if let a = m.acars {
                let ident = AviationLookup.resolveAcars(registration: a.registration, flightNumber: a.flightNumber, label: a.label)
                let tag = ident.tooltipText.isEmpty ? "" : " [\(ident.tooltipText)]"
                return "[\(df.string(from: m.timestamp))] \(m.freqMHzString) ICAO:\(m.icaoHex) \(a.registration) \(a.flightNumber)\(tag) [\(a.label) \(a.labelDescription)] \(a.text)"
            }
            return "[\(df.string(from: m.timestamp))] \(m.freqMHzString) \(m.srcType):\(m.srcHex)->\(m.dstType):\(m.dstHex) [\(m.frameType)] \(m.summary)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "VDL2")
    }

    public func saveAprsText() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let lines = aprsPackets.reversed().map { p in
            "[\(df.string(from: p.timestamp))] \(p.baudRate)bps \(p.freqMHzString) \(p.tnc2String)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "APRS")
    }

    public func saveDprsText() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let lines = dprsEvents.reversed().map { e in
            "[\(df.string(from: e.timestamp))] [\(e.kind)] \(e.callsign) \(e.text)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "DPRS")
    }

    public func saveFt8Text() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        df.timeZone = TimeZone(secondsFromGMT: 0)
        let lines = ft8Messages.reversed().map { m in
            String(format: "%@ %+5.1f %+4.1f %4.0f %@", df.string(from: m.timestamp), m.snrDb, m.dtSec, m.freqHz, m.text)
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "FT8")
    }

    public func saveCwText() {
        saveTextFile(cwLiveText, prefix: "CW")
    }

    public func saveAdsbText() {
        let lines = adsbAircraft.map { ac in
            let ident = AviationLookup.resolveAdsb(icaoHex: ac.icaoHex, callsign: ac.callsign)
            let cs = ac.callsign.isEmpty ? "-" : ac.callsign
            let tag = ident.tooltipText.isEmpty ? "" : " [\(ident.tooltipText)]"
            let alt = ac.altitudeFt.map { "\($0)ft" } ?? "-"
            let spd = ac.speedKt.map { String(format: "%.0fkt", $0) } ?? "-"
            let hdg = ac.headingDeg.map { String(format: "%.0fdeg", $0) } ?? "-"
            let pos = (ac.latitude != nil && ac.longitude != nil)
                ? String(format: "%.4f,%.4f", ac.latitude!, ac.longitude!) : "-"
            return "\(ac.icaoHex) \(cs)\(tag) \(alt) \(spd) \(hdg) \(pos) \(String(format: "%.1fdB x%d", ac.signalDbfs, ac.messageCount))"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "ADSB")
    }

    public func saveAisText() {
        let lines = aisVessels.map { v in
            let name = v.name.isEmpty ? "-" : v.name
            let spd = v.speedKt.map { String(format: "%.1fkt", $0) } ?? "-"
            let crs = v.courseDeg.map { String(format: "%.0fdeg", $0) } ?? "-"
            let dst = v.destination.isEmpty ? "-" : v.destination
            let pos = (v.latitude != nil && v.longitude != nil)
                ? String(format: "%.4f,%.4f", v.latitude!, v.longitude!) : "-"
            return "\(v.mmsi) \(name) [\(v.shipTypeLabel)] \(spd) \(crs) \(dst) Ch:\(v.channel) \(pos)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "AIS")
    }

    public func saveAprsStationsText() {
        let lines = aprsStations.map { st in
            let route = st.viaIgate.map { "via:IGate(\($0))" } ?? "direct"
            let pos = (st.latitude != nil && st.longitude != nil)
                ? String(format: "%.4f,%.4f", st.latitude!, st.longitude!) : "-"
            let alt = st.altitudeM.map { String(format: "%.0fm", $0) } ?? "-"
            let spd = st.speedKt.map { String(format: "%.0fkt", $0) } ?? "-"
            return "\(st.callsign) [\(st.packetType)] \(route) \(pos) \(alt) \(spd) \(st.lastBaud)bps \(st.comment)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "APRS_STATIONS")
    }

    public func saveDprsStationsText() {
        let lines = dprsStations.map { st in
            let pos = (st.latitude != nil && st.longitude != nil)
                ? String(format: "%.4f,%.4f", st.latitude!, st.longitude!) : "-"
            let alt = st.altitudeM.map { String(format: "%.0fm", $0) } ?? "-"
            return "\(st.callsign) [\(st.sourceKind)] \(pos) \(alt) \(st.message)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "DPRS_STATIONS")
    }

    public func saveSondeText() {
        let lines = sondeReadings.map { s in
            let pos = s.hasGps
                ? String(format: "alt=%.0fm %.4f,%.4f spd=%.1fm/s climb=%+.1fm/s", s.altitudeM, s.latitude, s.longitude, s.speedMs, s.climbMs)
                : "no-gps"
            return String(format: "%@ %@ #%u %@ %.1fV", s.sondeType, s.serial, s.frameNumber, pos, s.batteryV)
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "SONDE")
    }

    public func saveAmateurDigitalLog() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let lines = amateurDigitalEvents.reversed().map { e in
            "[\(df.string(from: e.timestamp))] [\(e.protocolName)] [\(e.kind)] \(e.callsign) \(e.detail)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "DIGITAL_VOICE")
    }

    public func clearDcrLog() {
        dcrEvents = []
        let avail = dcrState.mbeAvailable
        let ver = dcrState.mbeVersion
        let path = dcrState.mbePath
        dcrState = DcrDecodedState()
        dcrState.mbeAvailable = avail
        dcrState.mbeVersion = ver
        dcrState.mbePath = path
        dcr_demod_reset(dcrDemod)
    }

    public func saveDcrLog() {
        let lines = dcrEvents.reversed().map { e in
            let f = String(format: "%.5f MHz", Double(e.freqHz) / 1_000_000.0)
            let uc = e.userCode.map { String(format: "%03d", $0) } ?? "---"
            let enc = e.isEncrypted ? "秘話ON" : "平文"
            return "[\(e.timeString)] \(f) UC:\(uc) [\(enc)] \(e.callTypeLabel) SRC:\(e.srcId) DST:\(e.dstId) \(e.summary)"
        }.joined(separator: "\n")
        saveTextFile(lines, prefix: "DCR")
    }

    public func saveFt8WaterfallPNG() {
        guard let img = ft8WaterfallImage else { return }
        saveCGImagePNG(img, prefix: "FT8_WF")
    }

    public func saveCwWaterfallPNG() {
        guard let img = cwWaterfallImage else { return }
        saveCGImagePNG(img, prefix: "AMATEUR_WF")
    }

    public func saveUtilWaterfallPNG() {
        guard let img = utilWaterfallImage else { return }
        saveCGImagePNG(img, prefix: "UTIL_WF")
    }

    private var saveDirectoryURL: URL {
        ReceiverSettings.load().recordingDirectoryURL
    }

    private func saveTextFile(_ text: String, prefix: String) {
        let dir = saveDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(prefix)_\(timestampSlug()).txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            lastSavedPath = url.path
            statusMessage = "保存完了: \(url.lastPathComponent)"
        } catch {
            statusMessage = "保存エラー: \(error.localizedDescription)"
        }
    }

    private func saveCGImagePNG(_ img: CGImage, prefix: String) {
        let dir = saveDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(prefix)_\(timestampSlug()).png")
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { return }
        do {
            try data.write(to: url, options: .atomic)
            lastSavedPath = url.path
            statusMessage = "画像保存完了: \(url.lastPathComponent)"
        } catch {
            statusMessage = "画像保存エラー: \(error.localizedDescription)"
        }
    }

    private func timestampSlug() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        return df.string(from: Date())
    }

    private func startPollTimer() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollTick()
            }
        }
    }

    private func pollTick() {
        guard isRunning else { return }
        var bins = [Float](repeating: -90, count: 256)

        switch selectedMode {
        case .adsb:
            var st = AdsbStatus()
            adsb_demod_get_status(adsbDemod, &st)
            adsbFramesValid = st.frames_valid
            adsbFramesFixed = st.frames_fixed_1bit
            signalDbfs = st.signal_dbfs
            snrDb = max(0, st.signal_dbfs - st.noise_floor_dbfs)
            if rfDisplayMode != .off {
                adsb_demod_get_spectrum(adsbDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }

        case .ais:
            var st = AisStatus()
            ais_demod_get_status(aisDemod, &st)
            aisFramesA = st.frames_a
            aisFramesB = st.frames_b
            signalDbfs = st.signal_dbfs
            snrDb = st.snr_db
            if rfDisplayMode != .off {
                ais_demod_get_spectrum(aisDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }

        case .acars:
            var st = AcarsStatus()
            acars_demod_get_status(acarsDemod, &st)
            acarsCount = st.messages_ok
            acarsCrcFailures = st.crc_failures
            acarsChanCounts = [st.chan_ok.0, st.chan_ok.1, st.chan_ok.2, st.chan_ok.3]
            signalDbfs = st.signal_dbfs
            snrDb = st.snr_db
            if rfDisplayMode != .off {
                acars_demod_get_spectrum(acarsDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }

        case .vdl2:
            var st = Vdl2Status()
            vdl2_demod_get_status(vdl2Demod, &st)
            vdl2FramesOk = st.frames_ok
            vdl2CrcFailures = st.crc_failures
            vdl2RsCorrected = st.rs_corrected
            vdl2ChanCounts = [st.chan_ok.0, st.chan_ok.1, st.chan_ok.2, st.chan_ok.3]
            signalDbfs = st.signal_dbfs
            snrDb = st.snr_db
            if rfDisplayMode != .off {
                vdl2_demod_get_spectrum(vdl2Demod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }

        case .aprs:
            var st = AprsStatus()
            aprs_demod_get_status(aprsDemod, &st)
            aprsFrames1200 = st.frames_1200
            aprsFrames9600 = st.frames_9600
            aprsCrcErrors = st.crc_failures
            signalDbfs = st.signal_dbfs
            snrDb = st.snr_db
            if rfDisplayMode != .off {
                aprs_demod_get_spectrum(aprsDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }

        case .dprs:
            var st = DprsStatus()
            dprs_demod_get_status(dprsDemod, &st)
            dprsSynced = st.voice_sync_locked
            dprsHeadersOk = st.headers_ok
            dprsHeadersErr = st.headers_crc_err
            dprsSlowOk = st.slow_frames_ok
            signalDbfs = st.signal_dbfs
            snrDb = st.snr_db
            if rfDisplayMode != .off {
                dprs_demod_get_spectrum(dprsDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }

        case .sonde:
            var st = SondeStatus()
            sonde_demod_get_status(sondeDemod, &st)
            signalDbfs = st.signal_dbfs
            snrDb = st.snr_db
            if rfDisplayMode != .off {
                sonde_demod_get_spectrum(sondeDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }

        case .meteor:
            var st = MeteorStatus()
            meteor_demod_get_status(meteorDemod, &st)
            var xy = [Float](repeating: 0, count: 512)
            meteor_demod_get_constellation(meteorDemod, &xy, 256)
            var pts: [CGPoint] = []
            pts.reserveCapacity(256)
            for i in 0..<256 {
                pts.append(CGPoint(x: CGFloat(xy[i * 2]), y: CGFloat(xy[i * 2 + 1])))
            }
            var m = MeteorTelemetry()
            m.pllLocked = st.pll_locked
            m.syncLocked = st.sync_locked
            m.caduCount = st.cadu_count
            m.rsOk = st.rs_ok
            m.rsErr = st.rs_err
            m.linesDecoded = st.lines_decoded
            m.snrDb = st.snr_db
            m.cfoHz = st.cfo_hz
            m.constellation = pts
            meteorTelemetry = m
            snrDb = st.snr_db
            if rfDisplayMode != .off {
                meteor_demod_get_spectrum(meteorDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }
            if meteorDirty && !meteorPixels.isEmpty {
                meteorDirty = false
                let rows = meteorPixels.count / (meteorWidth * 3)
                if rows > 0 {
                    meteorImage = makeRgbImage(bytes: meteorPixels, width: meteorWidth, height: rows)
                }
            }

        case .wefax:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                radio_demod_get_spectrum_span(usbDemod, &bins, 256, 24_000)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }
            var wst = WefaxStatus()
            wefax_demod_get_status(wefaxDemod, &wst)
            var wm = WefaxStatusModel()
            wm.stateCode = Int(wst.state)
            wm.linesReceived = Int(wst.lines_received)
            wm.signalLevel = wst.signal_level
            wm.apt300Level = wst.apt300_level
            wm.apt450Level = wst.apt450_level
            wefaxStatus = wm
            if wefaxDirty && !wefaxPixels.isEmpty {
                wefaxDirty = false
                let rows = wefaxPixels.count / wefaxWidth
                if rows > 0 {
                    wefaxImage = makeGrayImage(bytes: wefaxPixels, width: wefaxWidth, height: rows)
                }
            }

        case .navtex:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                radio_demod_get_spectrum_span(usbDemod, &bins, 256, 24_000)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }
            var nst = NavtexStatus()
            navtex_demod_get_status(navtexDemod, &nst)
            navtexSynced = nst.synced
            navtexFecRepaired = nst.fec_repaired

        case .ft8:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                radio_demod_get_spectrum_span(usbDemod, &bins, 256, ft8RfSpanHz)
                spectrum = bins
                if rfDisplayMode.showsWaterfall {
                    pushDataWaterfallRow(bins)
                }
            }
            var fst = Ft8Status()
            ft8_demod_get_status(ft8Demod, &fst)
            var fm = Ft8StatusModel()
            fm.slotProgress = fst.slot_progress
            fm.slotSecondsRemaining = Int(fst.slot_seconds_remaining)
            fm.isDecoding = fst.decoding
            fm.totalDecoded = fst.total_decoded
            fm.lastSlotDecoded = Int(fst.last_slot_decoded)
            fm.signalLevel = fst.signal_level
            ft8Status = fm
            var wfBins = [Float](repeating: -90, count: ft8WfWidth)
            ft8_demod_get_waterfall_row(ft8Demod, &wfBins, Int32(ft8WfWidth))
            pushFt8WaterfallRow(wfBins)

        case .cw:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            cwChannelDbfs = rst.channel_dbfs
            cwSquelchOpen = rst.squelch_open
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                var spanBins = [Float](repeating: -90, count: cwWfWidth)
                radio_demod_get_spectrum_span(usbDemod, &spanBins, Int32(cwWfWidth), cwWaterfallSpanHz)
                spectrum = spanBins
                if rfDisplayMode.showsWaterfall {
                    pushCwWaterfallRow(spanBins)
                }
            }
            var cst = CwStatus()
            cw_demod_get_status(cwDemod, &cst)
            var cm = CwStatusModel()
            cm.wpm = cst.wpm
            cm.toneHz = cst.tone_hz
            cm.snrDb = cst.snr_db
            cm.keyDown = cst.key_down
            cm.charsDecoded = cst.chars_decoded
            cm.signalLevel = cst.signal_level
            cwStatus = cm
            var abins = [Float](repeating: -90, count: 128)
            cw_demod_get_audio_spectrum(cwDemod, &abins, 128)
            cwAudioSpectrum = abins

            if cwRxMode == .dv || cwRxMode == .c4fm || (cwAutoDigital && cwRxMode == .nfm) {
                var dst = DvC4fmStatus()
                dv_c4fm_demod_get_status(dvC4fmDemod, &dst)
                amateurDigital.detectedMode = Int(dst.detected_mode)
                amateurDigital.dvLocked = dst.dv_locked
                amateurDigital.ysfLocked = dst.ysf_locked
                amateurDigital.mbeAvailable = dst.mbe_available
                amateurDigital.dvHeadersOk = dst.dv_headers_ok
                amateurDigital.dvVoiceFrames = dst.dv_voice_frames
                amateurDigital.ysfFichOk = dst.ysf_fich_ok
                amateurDigital.ysfVoiceFrames = dst.ysf_voice_frames
            } else {
                amateurDigital.detectedMode = 0
                amateurDigital.dvLocked = false
                amateurDigital.ysfLocked = false
            }

        case .airband, .tokusho, .marine, .lcr, .dcr, .policeDigital, .fireDigital, .railDigital, .railAnalog:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            utilChannelDbfs = rst.channel_dbfs
            utilSquelchOpen = rst.squelch_open
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                var spanBins = [Float](repeating: -90, count: cwWfWidth)
                radio_demod_get_spectrum_span(usbDemod, &spanBins, Int32(cwWfWidth), utilWaterfallSpanHz)
                spectrum = spanBins
                if rfDisplayMode.showsWaterfall {
                    pushUtilWaterfallRow(spanBins)
                }
            }
            advanceUtilScanIfNeeded()
            if selectedMode == .dcr {
                var dst = DcrStatus()
                dcr_demod_get_status(dcrDemod, &dst)
                dcrState.locked = dst.locked
                dcrState.mbeAvailable = dst.mbe_available
                dcrState.voiceActive = dst.voice_active
                dcrState.isEncrypted = dst.is_encrypted
                dcrState.userCode = (dst.user_code <= 511) ? Int(dst.user_code) : nil
                dcrState.callType = Int(dst.call_type)
                dcrState.cipherType = Int(dst.cipher_type)
                dcrState.messageType = Int(dst.message_type)
                dcrState.srcId = dst.src_id
                dcrState.dstId = dst.dst_id
                dcrState.framesSynced = dst.frames_synced
                dcrState.sacchOk = dst.sacch_ok
                dcrState.voiceFrames = dst.voice_frames
                dcrState.signalDbfs = dst.signal_dbfs
            }

        case .sstv:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                radio_demod_get_spectrum_span(usbDemod, &bins, 256, dataRfSpanHz)
                spectrum = bins
                if rfDisplayMode.showsWaterfall { pushDataWaterfallRow(bins) }
            }
            var sst = SstvStatus()
            sstv_demod_get_status(sstvDemod, &sst)
            var sm = SstvStatusModel()
            sm.stateCode = Int(sst.state)
            sm.activeMode = SstvFormat(rawValue: Int(sst.active_mode)) ?? .auto
            sm.width = Int(sst.width)
            sm.height = Int(sst.height)
            sm.currentLine = Int(sst.current_line)
            sm.visCode = Int(sst.vis_code)
            sm.instFreqHz = sst.inst_freq_hz
            sm.imagesDecoded = sst.images_decoded
            sstvStatus = sm
            if sstvDirty && !sstvPixels.isEmpty && sstvImgWidth > 0 && sstvImgHeight > 0 {
                sstvDirty = false
                sstvImage = makeRgbImage(bytes: sstvPixels, width: sstvImgWidth, height: sstvImgHeight)
            }

        case .wspr:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                radio_demod_get_spectrum_span(usbDemod, &bins, 256, 24_000)
                spectrum = bins
                if rfDisplayMode.showsWaterfall { pushDataWaterfallRow(bins) }
            }
            var wst = WsprStatus()
            wspr_demod_get_status(wsprDemod, &wst)
            var wm = WsprStatusModel()
            wm.slotProgress = wst.slot_progress
            wm.slotSecondsRemaining = Int(wst.slot_seconds_remaining)
            wm.isDecoding = wst.decoding
            wm.totalDecoded = wst.total_decoded
            wm.lastSlotDecoded = Int(wst.last_slot_decoded)
            wm.signalLevel = wst.signal_level
            wsprStatus = wm
            var wbins = [Float](repeating: -90, count: wsprWfWidth)
            wspr_demod_get_waterfall_row(wsprDemod, &wbins, Int32(wsprWfWidth))
            pushWsprWaterfallRow(wbins)

        case .rtty:
            var rst = RadioStatus()
            radio_demod_get_status(usbDemod, &rst)
            signalDbfs = rst.signal_dbfs
            snrDb = rst.snr_db
            if rfDisplayMode != .off {
                radio_demod_get_spectrum_span(usbDemod, &bins, 256, 24_000)
                spectrum = bins
                if rfDisplayMode.showsWaterfall { pushDataWaterfallRow(bins) }
            }
            var pst = RttyPskStatus()
            rtty_psk_demod_get_status(rttyPskDemod, &pst)
            var rm = RttyPskStatusModel()
            rm.carrierHz = pst.carrier_hz
            rm.snrDb = pst.snr_db
            rm.carrierDetected = pst.carrier_detected
            rm.charsDecoded = pst.chars_decoded
            rm.signalLevel = pst.signal_level
            rttyStatus = rm
            var abins = [Float](repeating: -90, count: 256)
            rtty_psk_demod_get_audio_spectrum(rttyPskDemod, &abins, 256)
            rttyAudioSpectrum = abins

        case .ism:
            var ist = IsmStatus()
            ism_demod_get_status(ismDemod, &ist)
            signalDbfs = ist.signal_dbfs
            snrDb = ist.snr_db
            ismBurstsDetected = ist.bursts_detected
            ismPacketsDecoded = ist.packets_decoded
            if rfDisplayMode != .off {
                ism_demod_get_spectrum(ismDemod, &bins, 256)
                spectrum = bins
                if rfDisplayMode.showsWaterfall { pushDataWaterfallRow(bins) }
            }

        case .scanner:
            var pst = PanoStatus()
            pano_scanner_get_status(panoScanner, &pst)
            panoSweepProgress = pst.sweep_progress
            panoSweepsCompleted = pst.sweeps_completed
            panoCurrentHopHz = pst.current_hop_hz
            panoNoiseFloorDb = pst.noise_floor_db
            signalDbfs = pst.noise_floor_db
            var live = [Float](repeating: -90, count: panoWfWidth)
            var peak = [Float](repeating: -90, count: panoWfWidth)
            pano_scanner_get_bins(panoScanner, &live, &peak, Int32(panoWfWidth))
            panoLiveBins = live
            panoPeakBins = peak
            var row = [Float](repeating: -90, count: panoWfWidth)
            if pano_scanner_consume_sweep_row(panoScanner, &row, Int32(panoWfWidth)) {
                pushPanoWaterfallRow(row)
            }
            var rawPeaks = [PanoPeakC](repeating: PanoPeakC(), count: 64)
            let cnt = pano_scanner_get_peaks(panoScanner, &rawPeaks, 64)
            panoPeaks = (0..<Int(cnt)).map {
                let p = rawPeaks[$0]
                return PanoPeakModel(freqHz: p.freq_hz, powerDb: p.power_db, peakDb: p.peak_db, hits: p.hits)
            }
            snrDb = panoPeaks.first.map { max(0, $0.powerDb - pst.noise_floor_db) } ?? 0
        }
        if isAudioRecording {
            audioRecordingBytes = dataRecorder.bytesWritten
        }
    }

    private func pushWsprWaterfallRow(_ rowDb: [Float]) {
        let rowBytes = wsprWfWidth * 3
        if wsprWfPixels.count != rowBytes * wsprWfHeight {
            wsprWfPixels = Array(repeating: 0, count: rowBytes * wsprWfHeight)
        }
        wsprWfPixels.replaceSubrange(rowBytes..<(rowBytes * wsprWfHeight), with: wsprWfPixels[0..<(rowBytes * (wsprWfHeight - 1))])
        let minDb: Float = -65
        let maxDb: Float = -5
        for x in 0..<wsprWfWidth {
            let t = max(0, min(1, (rowDb[x] - minDb) / (maxDb - minDb)))
            let (r, g, b) = waterfallColor(t)
            wsprWfPixels[x * 3] = r
            wsprWfPixels[x * 3 + 1] = g
            wsprWfPixels[x * 3 + 2] = b
        }
        wsprWaterfallImage = makeRgbImage(bytes: wsprWfPixels, width: wsprWfWidth, height: wsprWfHeight)
    }

    private func pushPanoWaterfallRow(_ rowDb: [Float]) {
        let rowBytes = panoWfWidth * 3
        if panoWfPixels.count != rowBytes * panoWfHeight {
            panoWfPixels = Array(repeating: 0, count: rowBytes * panoWfHeight)
        }
        panoWfPixels.replaceSubrange(rowBytes..<(rowBytes * panoWfHeight), with: panoWfPixels[0..<(rowBytes * (panoWfHeight - 1))])
        let minDb: Float = -90
        let maxDb: Float = -15
        for x in 0..<panoWfWidth {
            let t = max(0, min(1, (rowDb[x] - minDb) / (maxDb - minDb)))
            let (r, g, b) = waterfallColor(t)
            panoWfPixels[x * 3] = r
            panoWfPixels[x * 3 + 1] = g
            panoWfPixels[x * 3 + 2] = b
        }
        panoWaterfallImage = makeRgbImage(bytes: panoWfPixels, width: panoWfWidth, height: panoWfHeight)
    }

    private func pushDataWaterfallRow(_ rowDb: [Float]) {
        let rowBytes = cwWfWidth * 3
        if dataWfPixels.count != rowBytes * cwWfHeight {
            dataWfPixels = Array(repeating: 0, count: rowBytes * cwWfHeight)
        }
        dataWfPixels.replaceSubrange(rowBytes..<(rowBytes * cwWfHeight), with: dataWfPixels[0..<(rowBytes * (cwWfHeight - 1))])
        let minDb: Float = -90
        let maxDb: Float = -15
        for x in 0..<cwWfWidth {
            let t = max(0, min(1, (rowDb[x] - minDb) / (maxDb - minDb)))
            let (r, g, b) = waterfallColor(t)
            dataWfPixels[x * 3] = r
            dataWfPixels[x * 3 + 1] = g
            dataWfPixels[x * 3 + 2] = b
        }
        dataWaterfallImage = makeRgbImage(bytes: dataWfPixels, width: cwWfWidth, height: cwWfHeight)
    }

    private func pushUtilWaterfallRow(_ rowDb: [Float]) {
        let rowBytes = cwWfWidth * 3
        if utilWfPixels.count != rowBytes * cwWfHeight {
            utilWfPixels = Array(repeating: 0, count: rowBytes * cwWfHeight)
        }
        utilWfPixels.replaceSubrange(rowBytes..<(rowBytes * cwWfHeight), with: utilWfPixels[0..<(rowBytes * (cwWfHeight - 1))])
        let minDb: Float = -90
        let maxDb: Float = -15
        for x in 0..<cwWfWidth {
            let t = max(0, min(1, (rowDb[x] - minDb) / (maxDb - minDb)))
            let (r, g, b) = waterfallColor(t)
            utilWfPixels[x * 3] = r
            utilWfPixels[x * 3 + 1] = g
            utilWfPixels[x * 3 + 2] = b
        }
        utilWaterfallImage = makeRgbImage(bytes: utilWfPixels, width: cwWfWidth, height: cwWfHeight)
    }

    private func pushCwWaterfallRow(_ rowDb: [Float]) {
        let rowBytes = cwWfWidth * 3
        if cwWfPixels.count != rowBytes * cwWfHeight {
            cwWfPixels = Array(repeating: 0, count: rowBytes * cwWfHeight)
        }
        cwWfPixels.replaceSubrange(rowBytes..<(rowBytes * cwWfHeight), with: cwWfPixels[0..<(rowBytes * (cwWfHeight - 1))])
        let minDb: Float = -90
        let maxDb: Float = -15
        for x in 0..<cwWfWidth {
            let t = max(0, min(1, (rowDb[x] - minDb) / (maxDb - minDb)))
            let (r, g, b) = waterfallColor(t)
            cwWfPixels[x * 3] = r
            cwWfPixels[x * 3 + 1] = g
            cwWfPixels[x * 3 + 2] = b
        }
        cwWaterfallImage = makeRgbImage(bytes: cwWfPixels, width: cwWfWidth, height: cwWfHeight)
    }

    private func pushFt8WaterfallRow(_ rowDb: [Float]) {
        let rowBytes = ft8WfWidth * 3
        if ft8WfPixels.count != rowBytes * ft8WfHeight {
            ft8WfPixels = Array(repeating: 0, count: rowBytes * ft8WfHeight)
        }
        // Auto-contrast noise floor tracking (25th percentile)
        if !rowDb.isEmpty {
            let sorted = rowDb.sorted()
            let p25 = sorted[sorted.count / 4]
            if p25 > -150 {
                ft8WfFloorDb += 0.15 * (p25 - ft8WfFloorDb)
            }
        }
        // Scroll existing rows down by 1 pixel
        ft8WfPixels.replaceSubrange(rowBytes..<(rowBytes * ft8WfHeight), with: ft8WfPixels[0..<(rowBytes * (ft8WfHeight - 1))])
        let minDb: Float = max(-95, min(-20, ft8WfFloorDb - 3))
        let maxDb: Float = minDb + 42
        for x in 0..<ft8WfWidth {
            let t = max(0, min(1, (rowDb[x] - minDb) / (maxDb - minDb)))
            let (r, g, b) = waterfallColor(t)
            ft8WfPixels[x * 3] = r
            ft8WfPixels[x * 3 + 1] = g
            ft8WfPixels[x * 3 + 2] = b
        }
        ft8WaterfallImage = makeRgbImage(bytes: ft8WfPixels, width: ft8WfWidth, height: ft8WfHeight)
    }

    private func waterfallColor(_ t: Float) -> (UInt8, UInt8, UInt8) {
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

    private func makeGrayImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func makeRgbImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 24,
            bytesPerRow: width * 3,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
