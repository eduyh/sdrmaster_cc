import CIsdbtDemod
import Foundation
import SDRMasterCore

private func usage() {
    print("""
    Usage: sdrmaster-cli [options]
      --list-devices                 List connected RTL-SDR devices
      --device <index>               RTL-SDR device index (default: 0)
      --scan                         Scan Japanese UHF channels
        --start <ch>                 Start UHF channel (default: 13)
        --end <ch>                   End UHF channel (default: 52)
      --channel <ch>                 Tune to UHF channel (13..52)
        --gain <auto|dB>             Tuner gain (default: auto)
        --ppm <int>                  Frequency correction in PPM (default: 0)
        --invert-iq                  Invert I/Q spectrum
        --duration <sec>             Capture duration in seconds (default: 15)
        --record-ts <path>           Save lossless MPEG-TS (.ts) + .srt
        --record-mp4 <path>          Save QuickTime-compatible MP4 (.mp4) + .srt
        --no-srt                     Disable .srt subtitle sidecar export
      --help                         Show this help
    """)
}

private func parseArgs() -> [String: String] {
    var out: [String: String] = [:]
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        let a = args[i]
        if a.hasPrefix("--") {
            let key = String(a.dropFirst(2))
            if i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                out[key] = args[i + 1]
                i += 2
            } else {
                out[key] = "true"
                i += 1
            }
        } else {
            i += 1
        }
    }
    return out
}

let opts = parseArgs()

if opts["help"] != nil || opts.isEmpty {
    usage()
    exit(0)
}

if opts["list-devices"] != nil {
    let devs = ReceiverEngine.listDevices()
    if devs.isEmpty {
        print("No RTL-SDR devices found.")
        exit(1)
    }
    print("Found \(devs.count) RTL-SDR device(s):")
    for d in devs {
        print("  [\(d.index)] \(d.displayLabel)")
    }
    exit(0)
}

let sdr = rtlsdr_src_create()!
defer { rtlsdr_src_destroy(sdr) }
let demod = isdbt_demod_create()!
defer { isdbt_demod_destroy(demod) }
isdbt_demod_configure_input(demod, 2048000.0, 250000.0)
if opts["invert-iq"] != nil {
    isdbt_demod_set_invert_iq(demod, true)
}

let devIndex = Int32(opts["device"] ?? "0") ?? 0
guard rtlsdr_src_open(sdr, devIndex) == 0 else {
    print("ERROR: Failed to open RTL-SDR device \(devIndex)")
    exit(1)
}

// Print tuner gains
var gains = Array(repeating: Int32(0), count: 64)
let gCount = Int(rtlsdr_src_get_gains(sdr, &gains, 64))
let gainList = gains.prefix(max(0, gCount)).map { Double($0) / 10.0 }
let v4Tag = rtlsdr_src_is_blog_v4(sdr) ? " [Blog V4]" : ""
print("Opened RTL-SDR device \(devIndex)\(v4Tag) (gains dB: \(gainList.map { String(format: "%.1f", $0) }.joined(separator: ", ")))")

if let gainOpt = opts["gain"] {
    if gainOpt == "auto" {
        rtlsdr_src_set_gain_auto(sdr, true)
    } else if let gDb = Double(gainOpt) {
        let gTenth = Int32((gDb * 10.0).rounded())
        rtlsdr_src_set_gain_tenth_db(sdr, gTenth)
        print("Manual gain set to \(String(format: "%.1f", Double(gTenth) / 10.0)) dB")
    }
}
if let ppmStr = opts["ppm"], let ppm = Int32(ppmStr) {
    rtlsdr_src_set_ppm(sdr, ppm)
    print("PPM correction set to \(ppm)")
}

final class CliContext {
    let demod: OpaquePointer
    let tsParser = TransportStreamParser()
    let caption = AribCaptionDecoder()
    var tsRecorder: TsRecorder?
    var mp4Recorder: TsRecorder?
    var srtWriter: SubtitleSrtWriter?
    var lastService = ""
    var lastTitle = ""

    init(demod: OpaquePointer) {
        self.demod = demod
        tsParser.onMetadataUpdated = { [weak self] snap in
            guard let self else { return }
            if !snap.serviceName.isEmpty && snap.serviceName != self.lastService {
                self.lastService = snap.serviceName
                print("  [SDT] Station: \(snap.serviceName) (SID=0x\(String(snap.serviceId, radix: 16)))")
            }
            if let p = snap.presentProgram, !p.title.isEmpty && p.title != self.lastTitle {
                self.lastTitle = p.title
                print("  [EIT] Program: \(p.title) (\(p.timeRangeString))")
            }
        }
        tsParser.onCaptionPesPacket = { [weak self] pes in
            self?.caption.feedPesPacket(pes)
        }
        caption.onCaption = { [weak self] msg in
            self?.srtWriter?.recordCaption(msg)
            if let msg {
                print("  [CAPTION] \(msg.lines.joined(separator: " / "))")
            }
        }
    }
}

let ctx = CliContext(demod: demod)
let ctxPtr = Unmanaged.passUnretained(ctx).toOpaque()

isdbt_demod_set_ts_callback(demod, { pkt, ud in
    guard let pkt, let ud else { return }
    let c = Unmanaged<CliContext>.fromOpaque(ud).takeUnretainedValue()
    let buf = UnsafeBufferPointer(start: pkt, count: 188)
    c.tsParser.feedPacket(buf)
    c.tsRecorder?.feedTsPacket(buf)
    c.mp4Recorder?.feedTsPacket(buf)
}, ctxPtr)

rtlsdr_src_start(sdr, { buf, len, ud in
    guard let buf, let ud else { return }
    let c = Unmanaged<CliContext>.fromOpaque(ud).takeUnretainedValue()
    isdbt_demod_feed_iq_u8(c.demod, buf, len)
}, ctxPtr)

if opts["scan"] != nil {
    let startCh = Int(opts["start"] ?? "13") ?? 13
    let endCh = Int(opts["end"] ?? "52") ?? 52
    print("Scanning UHF \(startCh)ch .. \(endCh)ch ...")
    var foundCount = 0

    for ch in startCh...endCh {
        ctx.tsParser.reset()
        ctx.lastService = ""
        ctx.lastTitle = ""
        isdbt_demod_reset(demod)
        let freqMHz = Double(rtlsdr_src_uhf_channel_freq_hz(Int32(ch))) / 1e6
        rtlsdr_src_tune_channel(sdr, Int32(ch))

        var lockedOfdm = false
        var st = IsdbtStatus()
        for _ in 0..<6 {
            usleep(120_000)
            isdbt_demod_get_status(demod, &st)
            if st.ofdm_locked {
                lockedOfdm = true
                break
            }
        }

        if lockedOfdm {
            for _ in 0..<25 {
                usleep(200_000)
                isdbt_demod_get_status(demod, &st)
                if !ctx.tsParser.snapshot.serviceName.isEmpty { break }
            }
            if st.tmcc_locked || st.ts_locked || st.snr_db > 2.0 {
                foundCount += 1
                let name = ctx.tsParser.snapshot.serviceName.isEmpty ? "(no SDT)" : ctx.tsParser.snapshot.serviceName
                let title = ctx.tsParser.snapshot.presentProgram?.title ?? ""
                print(String(format: "  HIT  ch%02d (%.2f MHz): level=%.1fdBFS ofdm=%d tmcc=%d ts=%d GI=1/%d SNR=%.1fdB CFO=%.0fHz pkts=%llu station=%@ %@",
                             ch, freqMHz, st.signal_level_dbfs, st.ofdm_locked ? 1 : 0, st.tmcc_locked ? 1 : 0,
                             st.ts_locked ? 1 : 0, st.guard_interval_denom, st.snr_db, st.cfo_hz, st.ts_packets, name, title))
            } else {
                print(String(format: "  ---  ch%02d (%.2f MHz): level=%.1fdBFS (no lock)", ch, freqMHz, st.signal_level_dbfs))
            }
        } else {
            print(String(format: "  ---  ch%02d (%.2f MHz): level=%.1fdBFS", ch, freqMHz, st.signal_level_dbfs))
        }
    }
    rtlsdr_src_stop(sdr)
    print("Scan finished. Found \(foundCount) channel(s).")
    exit(0)
}

if let chStr = opts["channel"], let ch = Int(chStr), (13...52).contains(ch) {
    let duration = Int(opts["duration"] ?? "15") ?? 15
    let exportSrt = (opts["no-srt"] == nil)
    var primaryMediaPath: String? = nil
    if let tsPath = opts["record-ts"] {
        let rec = TsRecorder()
        try rec.start(outputURL: URL(fileURLWithPath: tsPath), format: .ts)
        ctx.tsRecorder = rec
        primaryMediaPath = tsPath
        print("Recording TS -> \(tsPath)")
    }
    if let mp4Path = opts["record-mp4"] {
        let rec = TsRecorder()
        try rec.start(outputURL: URL(fileURLWithPath: mp4Path), format: .mp4)
        ctx.mp4Recorder = rec
        primaryMediaPath = primaryMediaPath ?? mp4Path
        print("Recording MP4 -> \(mp4Path)")
    }
    if exportSrt, let mediaPath = primaryMediaPath {
        let writer = SubtitleSrtWriter()
        writer.start(mediaURL: URL(fileURLWithPath: mediaPath))
        ctx.srtWriter = writer
        print("Recording SRT -> \(URL(fileURLWithPath: mediaPath).deletingPathExtension().appendingPathExtension("srt").path)")
    }

    let freqMHz = Double(rtlsdr_src_uhf_channel_freq_hz(Int32(ch))) / 1e6
    print(String(format: "Tuning UHF %dch (%.6f MHz) for %ds ...", ch, freqMHz, duration))
    rtlsdr_src_tune_channel(sdr, Int32(ch))
    usleep(50_000)
    isdbt_demod_reset(demod)

    for sec in 1...duration {
        sleep(1)
        var st = IsdbtStatus()
        isdbt_demod_get_status(demod, &st)
        print(String(format: "[%02ds] lvl=%.1fdBFS ofdm=%d tmcc=%d ts=%d GI=1/%d mod=%d rate=%d/%d I=%d SNR=%.1fdB MER=%.1fdB CFO=%.0fHz SCO=%.1fppm pkts=%llu rs_corr=%llu rs_bad=%llu",
                     sec, st.signal_level_dbfs, st.ofdm_locked ? 1 : 0, st.tmcc_locked ? 1 : 0, st.ts_locked ? 1 : 0,
                     st.guard_interval_denom, st.modulation, st.code_rate_num, st.code_rate_den, st.time_interleaving,
                     st.snr_db, st.mer_db, st.cfo_hz, st.sco_ppm, st.ts_packets, st.rs_corrected_bytes, st.rs_uncorrectable))
    }

    rtlsdr_src_stop(sdr)
    if let url = ctx.tsRecorder?.stop() {
        print("Saved TS: \(url.path)")
    }
    if let url = ctx.mp4Recorder?.stop() {
        print("Saved MP4: \(url.path)")
    }
    if let srtURL = ctx.srtWriter?.finish() {
        print("Saved SRT: \(srtURL.path)")
    }
    exit(0)
}

usage()
exit(1)
