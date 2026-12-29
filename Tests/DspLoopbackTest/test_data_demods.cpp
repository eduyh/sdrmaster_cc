#include "../../Sources/CIsdbtDemod/include/aprs_demod.h"
#include "../../Sources/CIsdbtDemod/include/cw_demod.h"
#include "../../Sources/CIsdbtDemod/include/dprs_demod.h"
#include "../../Sources/CIsdbtDemod/include/ft8_demod.h"

#include "../../Sources/CIsdbtDemod/ft8_lib/constants.h"
#include "../../Sources/CIsdbtDemod/ft8_lib/encode.h"
#include "../../Sources/CIsdbtDemod/ft8_lib/message.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <random>
#include <string>
#include <vector>

namespace {

constexpr double TWO_PI = 6.28318530717958647692;
constexpr double IQ_FS = 2048000.0;
constexpr double AUDIO_FS = 48000.0;

static uint16_t crc16_ccitt(const uint8_t *data, size_t len) {
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        for (int b = 0; b < 8; ++b) {
            if (crc & 1u) crc = static_cast<uint16_t>((crc >> 1) ^ 0x8408u);
            else crc >>= 1;
        }
    }
    return static_cast<uint16_t>(crc ^ 0xFFFFu);
}

static void append_ax25_call(std::vector<uint8_t> &out, const char *call, int ssid, bool is_last) {
    size_t n = std::strlen(call);
    for (size_t i = 0; i < 6; ++i) {
        uint8_t c = (i < n) ? static_cast<uint8_t>(call[i]) : ' ';
        out.push_back(static_cast<uint8_t>(c << 1));
    }
    out.push_back(static_cast<uint8_t>(0x60u | ((ssid & 0x0F) << 1) | (is_last ? 0x01u : 0x00u)));
}

static std::vector<uint8_t> make_ax25_ui(const char *dest, const char *src, const char *info) {
    std::vector<uint8_t> f;
    append_ax25_call(f, dest, 0, false);
    append_ax25_call(f, src, 9, true);
    f.push_back(0x03); // UI
    f.push_back(0xF0); // No layer 3
    for (const char *p = info; *p; ++p) f.push_back(static_cast<uint8_t>(*p));
    return f;
}

static std::vector<int> hdlc_encode_nrzi(const std::vector<uint8_t> &payload, int preamble_flags, int postamble_flags) {
    std::vector<int> raw;
    auto push_flag = [&]() {
        uint8_t fl = 0x7Eu;
        for (int b = 0; b < 8; ++b) raw.push_back((fl >> b) & 1);
    };
    for (int i = 0; i < preamble_flags; ++i) push_flag();

    uint16_t fcs = crc16_ccitt(payload.data(), payload.size());
    std::vector<uint8_t> full = payload;
    full.push_back(static_cast<uint8_t>(fcs & 0xFF));
    full.push_back(static_cast<uint8_t>((fcs >> 8) & 0xFF));

    int ones = 0;
    for (uint8_t byte : full) {
        for (int b = 0; b < 8; ++b) {
            int bit = (byte >> b) & 1;
            raw.push_back(bit);
            if (bit == 1) {
                ones++;
                if (ones == 5) {
                    raw.push_back(0); // bit stuff
                    ones = 0;
                }
            } else {
                ones = 0;
            }
        }
    }
    for (int i = 0; i < postamble_flags; ++i) push_flag();

    // NRZI encode: 0 -> toggle, 1 -> stay
    std::vector<int> nrzi;
    nrzi.reserve(raw.size());
    int level = 0;
    for (int bit : raw) {
        if (bit == 0) level ^= 1;
        nrzi.push_back(level);
    }
    return nrzi;
}

// ===== Test 1: APRS Dual-Channel (1200 AFSK + 9600 G3RUH FSK) =====

struct AprsCollector {
    std::vector<std::pair<int, std::vector<uint8_t>>> rx;
    static void on_frame(const uint8_t *bytes, int len, int baud, uint32_t, float, void *ud) {
        auto *self = static_cast<AprsCollector *>(ud);
        self->rx.emplace_back(baud, std::vector<uint8_t>(bytes, bytes + len));
    }
};

static bool test_aprs() {
    printf("=== Test 1: APRS Dual-Channel (1200 AFSK + 9600 G3RUH) ===\n");
    const uint32_t center_hz = 144420000;
    const uint32_t f1200_hz = 144660000; // IF +240 kHz
    const uint32_t f9600_hz = 144640000; // IF +220 kHz

    auto pkt1200 = make_ax25_ui("APRS", "JA1ABC", "!3441.62N/13530.14E>APRS1200");
    auto pkt9600 = make_ax25_ui("APRS", "JG3XYZ", "!3540.91N/13946.02E>APRS9600");

    auto nrzi1200 = hdlc_encode_nrzi(pkt1200, 30, 8);
    auto nrzi9600 = hdlc_encode_nrzi(pkt9600, 40, 8);

    // G3RUH scramble 9600 NRZI (x^17 + x^12 + 1)
    std::vector<int> scr9600;
    scr9600.reserve(nrzi9600.size());
    uint32_t lfsr = 0;
    for (int bit : nrzi9600) {
        int out = bit ^ static_cast<int>((lfsr >> 11) & 1u) ^ static_cast<int>((lfsr >> 16) & 1u);
        lfsr = ((lfsr << 1) | static_cast<uint32_t>(out)) & 0x1FFFFu;
        scr9600.push_back(out);
    }

    double dur1200 = nrzi1200.size() / 1200.0 + 0.05;
    double dur9600 = scr9600.size() / 9600.0 + 0.05;
    size_t n_iq = static_cast<size_t>(IQ_FS * std::max(dur1200, dur9600));
    std::vector<uint8_t> iq(n_iq * 2);

    std::mt19937 rng(123);
    std::normal_distribution<double> gauss(0.0, 0.04);

    double ph_afsk = 0.0;
    double ph_rf1 = 0.0, ph_rf2 = 0.0;
    const double if1 = static_cast<double>(f1200_hz) - center_hz;
    const double if2 = static_cast<double>(f9600_hz) - center_hz;

    for (size_t i = 0; i < n_iq; ++i) {
        double t = i / IQ_FS;
        // 1200 bps Bell 202 AFSK on +240 kHz
        double s1_re = 0.0, s1_im = 0.0;
        size_t b1 = static_cast<size_t>(t * 1200.0);
        if (b1 < nrzi1200.size()) {
            double af = nrzi1200[b1] ? 1200.0 : 2200.0;
            ph_afsk += TWO_PI * af / IQ_FS;
            double fm_dev = 3000.0 * std::sin(ph_afsk);
            ph_rf1 += TWO_PI * (if1 + fm_dev) / IQ_FS;
            s1_re = 0.35 * std::cos(ph_rf1);
            s1_im = 0.35 * std::sin(ph_rf1);
        }

        // 9600 bps G3RUH FSK on +220 kHz
        double s2_re = 0.0, s2_im = 0.0;
        size_t b2 = static_cast<size_t>(t * 9600.0);
        if (b2 < scr9600.size()) {
            double sym = scr9600[b2] ? 1.0 : -1.0;
            ph_rf2 += TWO_PI * (if2 + sym * 3000.0) / IQ_FS;
            s2_re = 0.35 * std::cos(ph_rf2);
            s2_im = 0.35 * std::sin(ph_rf2);
        }

        double re = std::clamp(s1_re + s2_re + gauss(rng), -1.0, 1.0);
        double im = std::clamp(s1_im + s2_im + gauss(rng), -1.0, 1.0);
        iq[2 * i] = static_cast<uint8_t>(std::lround(re * 127.5 + 127.5));
        iq[2 * i + 1] = static_cast<uint8_t>(std::lround(im * 127.5 + 127.5));
    }

    AprsDemodContext *ctx = aprs_demod_create();
    AprsCollector col;
    aprs_demod_set_callback(ctx, &AprsCollector::on_frame, &col);
    aprs_demod_configure(ctx, IQ_FS, center_hz, f1200_hz, true, f9600_hz, true);
    aprs_demod_feed_iq_u8(ctx, iq.data(), iq.size());

    AprsStatus st{};
    aprs_demod_get_status(ctx, &st);
    aprs_demod_destroy(ctx);

    bool ok1200 = false, ok9600 = false;
    for (const auto &item : col.rx) {
        if (item.first == 1200 && item.second == pkt1200) ok1200 = true;
        if (item.first == 9600 && item.second == pkt9600) ok9600 = true;
    }
    printf("  1200=%llu (match=%d) 9600=%llu (match=%d) crc_err=%llu\n",
           (unsigned long long)st.frames_1200, ok1200,
           (unsigned long long)st.frames_9600, ok9600,
           (unsigned long long)st.crc_failures);
    bool pass = ok1200 && ok9600;
    printf(pass ? "  PASS!\n\n" : "  FAIL!\n\n");
    return pass;
}

// ===== Test 2: D-PRS (D-STAR 4800 GMSK, normal & inverted polarity) =====

struct DprsCollector {
    std::vector<DprsHeaderInfo> headers;
    std::vector<uint8_t> gpsa_bytes;
    std::vector<std::string> msg20;
    static void on_hdr(const DprsHeaderInfo *hdr, void *ud) {
        static_cast<DprsCollector *>(ud)->headers.push_back(*hdr);
    }
    static void on_slow(int kind, const uint8_t *data, int len, void *ud) {
        auto *self = static_cast<DprsCollector *>(ud);
        if (kind == 0) {
            self->gpsa_bytes.insert(self->gpsa_bytes.end(), data, data + len);
        } else if (kind == 1) {
            self->msg20.emplace_back(reinterpret_cast<const char *>(data), len);
        }
    }
};

static std::vector<int> build_dstar_stream_bits(
    const char *rpt2, const char *rpt1, const char *your, const char *my, const char *ext,
    const char *gpsa_str, const char *msg20_str
) {
    // 1. Build 41-byte radio header
    uint8_t hdr[41]{};
    hdr[0] = 0x00; hdr[1] = 0x00; hdr[2] = 0x00;
    auto put_field = [&](int off, int len, const char *s) {
        size_t sl = std::strlen(s);
        for (int i = 0; i < len; ++i) hdr[off + i] = (i < static_cast<int>(sl)) ? static_cast<uint8_t>(s[i]) : ' ';
    };
    put_field(3, 8, rpt2);
    put_field(11, 8, rpt1);
    put_field(19, 8, your);
    put_field(27, 8, my);
    put_field(35, 4, ext);
    uint16_t crc = crc16_ccitt(hdr, 39);
    hdr[39] = static_cast<uint8_t>(crc & 0xFF);
    hdr[40] = static_cast<uint8_t>((crc >> 8) & 0xFF);

    // 2. Conv encode K=3 rate-1/2 (G1=1+D+D^2, G2=1+D^2)
    int coded[660]{};
    int state = 0;
    for (int t = 0; t < 330; ++t) {
        int b = (t < 328) ? ((hdr[t / 8] >> (t % 8)) & 1) : 0;
        int d1 = state & 1;
        int d2 = (state >> 1) & 1;
        coded[t * 2] = b ^ d1 ^ d2;
        coded[t * 2 + 1] = b ^ d2;
        state = ((state << 1) | b) & 3;
    }

    // 3. Interleave (24 rows: rows 0..11 have 28 cols, rows 12..23 have 27 cols)
    int inter[660]{};
    int pos = 0;
    for (int r = 0; r < 24; ++r) {
        int cols = (r < 12) ? 28 : 27;
        for (int c = 0; c < cols; ++c) {
            inter[pos++] = coded[c * 24 + r];
        }
    }

    // 4. Scramble (x^7 + x^4 + 1, init 0x7F)
    int scr[660]{};
    uint8_t sr = 0x7Fu;
    for (int i = 0; i < 660; ++i) {
        uint8_t fb = static_cast<uint8_t>(((sr >> 6) ^ (sr >> 3)) & 1u);
        sr = static_cast<uint8_t>(((sr << 1) | fb) & 0x7Fu);
        scr[i] = inter[i] ^ fb;
    }

    std::vector<int> bits;
    // Bit sync preamble (64 alternating bits)
    for (int i = 0; i < 64; ++i) bits.push_back((i & 1) ? 0 : 1);
    // 15-bit frame sync 111011001010000 (0x7650)
    const uint16_t fsync = 0x7650u;
    for (int i = 14; i >= 0; --i) bits.push_back((fsync >> i) & 1);
    // 660 scrambled header bits
    for (int i = 0; i < 660; ++i) bits.push_back(scr[i]);

    // Build slow-data mini-frames (pairs of 3-byte blocks, 10 mini-frames per 21-frame superframe)
    std::vector<std::array<uint8_t, 6>> minis;
    size_t glen = std::strlen(gpsa_str);
    for (size_t off = 0; off < glen; off += 5) {
        std::array<uint8_t, 6> m{};
        m.fill(0x66);
        int n = static_cast<int>(std::min<size_t>(5, glen - off));
        m[0] = static_cast<uint8_t>(0x30 | n);
        for (int i = 0; i < n; ++i) m[1 + i] = static_cast<uint8_t>(gpsa_str[off + i]);
        minis.push_back(m);
    }
    // 20-char message (4 chunks)
    for (int chunk = 0; chunk < 4; ++chunk) {
        std::array<uint8_t, 6> m{};
        m[0] = static_cast<uint8_t>(0x40 | chunk);
        for (int i = 0; i < 5; ++i) {
            int idx = chunk * 5 + i;
            m[1 + i] = (idx < static_cast<int>(std::strlen(msg20_str))) ? static_cast<uint8_t>(msg20_str[idx]) : ' ';
        }
        minis.push_back(m);
    }
    // Header repeat (0x5x)
    for (int off = 0; off < 41; off += 5) {
        std::array<uint8_t, 6> m{};
        m.fill(0x66);
        int n = std::min(5, 41 - off);
        m[0] = static_cast<uint8_t>(0x50 | n);
        for (int i = 0; i < n; ++i) m[1 + i] = hdr[off + i];
        minis.push_back(m);
    }

    const uint8_t scram[3] = {0x70u, 0x4Fu, 0x93u};
    auto push_dv_frame = [&](uint8_t s0, uint8_t s1, uint8_t s2) {
        for (int i = 0; i < 72; ++i) bits.push_back((i & 1) ? 1 : 0); // dummy AMBE voice
        const uint8_t sb[3] = {s0, s1, s2};
        for (int bi = 0; bi < 3; ++bi) {
            for (int b = 0; b < 8; ++b) bits.push_back((sb[bi] >> b) & 1);
        }
    };

    size_t mini_idx = 0;
    for (int sf = 0; sf < 4; ++sf) {
        push_dv_frame(0x55, 0x2D, 0x16); // frame 0 sync (unscrambled)
        for (int p = 0; p < 10; ++p) {
            std::array<uint8_t, 6> m{};
            m.fill(0x66);
            if (mini_idx < minis.size()) m = minis[mini_idx++];
            push_dv_frame(m[0] ^ scram[0], m[1] ^ scram[1], m[2] ^ scram[2]);
            push_dv_frame(m[3] ^ scram[0], m[4] ^ scram[1], m[5] ^ scram[2]);
        }
    }
    return bits;
}

static bool run_dprs_case(const char *label, double polarity) {
    const char *gpsa = "$$CRCCE3E,AE5PL-T>API282,DSTAR*:!3302.39N/09644.66W>/.\r";
    const char *msg20 = "HELLO D-STAR WORLD! ";
    auto bits = build_dstar_stream_bits("JP3YXX G", "JP3YXX B", "CQCQCQ", "JA3XYZ", "5100", gpsa, msg20);

    size_t n_iq = static_cast<size_t>((bits.size() / 4800.0 + 0.04) * IQ_FS);
    std::vector<uint8_t> iq(n_iq * 2);
    std::mt19937 rng(77);
    std::normal_distribution<double> gauss(0.0, 0.04);

    double ph = 0.0;
    const double if_hz = 250000.0;
    for (size_t i = 0; i < n_iq; ++i) {
        size_t bi = static_cast<size_t>((i / IQ_FS) * 4800.0);
        double sym = (bi < bits.size()) ? (bits[bi] ? 1.0 : -1.0) : 0.0;
        ph += TWO_PI * (if_hz + sym * polarity * 1200.0) / IQ_FS;
        double re = std::clamp(0.45 * std::cos(ph) + gauss(rng), -1.0, 1.0);
        double im = std::clamp(0.45 * std::sin(ph) + gauss(rng), -1.0, 1.0);
        iq[2 * i] = static_cast<uint8_t>(std::lround(re * 127.5 + 127.5));
        iq[2 * i + 1] = static_cast<uint8_t>(std::lround(im * 127.5 + 127.5));
    }

    DprsDemodContext *ctx = dprs_demod_create();
    DprsCollector col;
    dprs_demod_set_callbacks(ctx, &DprsCollector::on_hdr, &DprsCollector::on_slow, &col);
    dprs_demod_configure(ctx, IQ_FS, if_hz);
    dprs_demod_feed_iq_u8(ctx, iq.data(), iq.size());

    DprsStatus st{};
    dprs_demod_get_status(ctx, &st);
    dprs_demod_destroy(ctx);

    bool hdr_ok = false;
    for (const auto &h : col.headers) {
        if (std::string(h.my_call) == "JA3XYZ" && std::string(h.your_call) == "CQCQCQ" &&
            std::string(h.rpt1) == "JP3YXX B" && std::string(h.rpt2) == "JP3YXX G") {
            hdr_ok = true;
        }
    }
    std::string gpsa_rx(col.gpsa_bytes.begin(), col.gpsa_bytes.end());
    bool gpsa_ok = gpsa_rx.find(gpsa) != std::string::npos;
    bool msg_ok = false;
    for (const auto &m : col.msg20) {
        if (m == msg20) msg_ok = true;
    }

    printf("  [%s] headers_ok=%llu (match=%d) slow_ok=%llu gpsa=%d msg20=%d\n",
           label, (unsigned long long)st.headers_ok, hdr_ok,
           (unsigned long long)st.slow_frames_ok, gpsa_ok, msg_ok);
    return hdr_ok && gpsa_ok && msg_ok && st.headers_ok >= 2;
}

static bool test_dprs() {
    printf("=== Test 2: D-PRS (D-STAR 4800 GMSK) ===\n");
    bool p1 = run_dprs_case("normal polarity", 1.0);
    bool p2 = run_dprs_case("inverted polarity", -1.0);
    bool pass = p1 && p2;
    printf(pass ? "  PASS!\n\n" : "  FAIL!\n\n");
    return pass;
}

// ===== Test 3: CW (International + Japanese Wabun) =====

static void append_morse_tone(std::vector<float> &buf, double &ph, double tone_hz, int ms, bool on) {
    int n = static_cast<int>(AUDIO_FS * ms / 1000.0);
    for (int i = 0; i < n; ++i) {
        float env = on ? 0.6f : 0.0f;
        if (on && i < 48) env *= static_cast<float>(i) / 48.0f;
        if (on && n - i < 48) env *= static_cast<float>(n - i) / 48.0f;
        ph += TWO_PI * tone_hz / AUDIO_FS;
        buf.push_back(env * static_cast<float>(std::sin(ph)));
    }
}

static void encode_morse_seq(std::vector<float> &buf, double &ph, double tone_hz, int dot_ms, const std::vector<std::string> &syms) {
    for (const auto &s : syms) {
        if (s == " ") {
            append_morse_tone(buf, ph, tone_hz, dot_ms * 4, false); // extra gap -> total 7 dots
            continue;
        }
        for (size_t i = 0; i < s.size(); ++i) {
            append_morse_tone(buf, ph, tone_hz, s[i] == '.' ? dot_ms : dot_ms * 3, true);
            if (i + 1 < s.size()) append_morse_tone(buf, ph, tone_hz, dot_ms, false);
        }
        append_morse_tone(buf, ph, tone_hz, dot_ms * 3, false);
    }
    append_morse_tone(buf, ph, tone_hz, dot_ms * 10, false);
}

static bool test_cw() {
    printf("=== Test 3: CW Morse (Intl + Wabun) ===\n");
    std::mt19937 rng(99);
    std::normal_distribution<float> gauss(0.0f, 0.04f);

    // 3a: International 18 WPM: "CQ CQ DE JA1ABC K"
    {
        std::vector<float> audio;
        double ph = 0.0;
        int dot_ms = static_cast<int>(1200.0 / 18.0);
        append_morse_tone(audio, ph, 700.0, 200, false);
        encode_morse_seq(audio, ph, 700.0, dot_ms, {
            "-.-.", "--.-", " ",
            "-.-.", "--.-", " ",
            "-..", ".", " ",
            ".---", ".-", ".----", ".-", "-...", "-.-.", " ",
            "-.-"
        });
        for (float &x : audio) x += gauss(rng);

        CwDemodContext *ctx = cw_demod_create();
        std::string out;
        cw_demod_configure(ctx, 700.0f, 150.0f, false, false, 18.0f);
        cw_demod_set_char_callback(ctx, [](const char *s, void *ud) {
            *static_cast<std::string *>(ud) += s;
        }, &out);
        cw_demod_feed_audio_48k(ctx, audio.data(), static_cast<int>(audio.size()));
        cw_demod_destroy(ctx);

        printf("  Intl RX: \"%s\"\n", out.c_str());
        if (out.find("CQ CQ DE JA1ABC K") == std::string::npos) {
            printf("  FAIL!\n\n");
            return false;
        }
    }

    // 3b: Wabun 18 WPM: "イロハ"
    {
        std::vector<float> audio;
        double ph = 0.0;
        int dot_ms = static_cast<int>(1200.0 / 18.0);
        append_morse_tone(audio, ph, 700.0, 200, false);
        encode_morse_seq(audio, ph, 700.0, dot_ms, {
            ".-", ".-.-", "-..."
        });
        for (float &x : audio) x += gauss(rng);

        CwDemodContext *ctx = cw_demod_create();
        std::string out;
        cw_demod_configure(ctx, 700.0f, 150.0f, false, true, 18.0f);
        cw_demod_set_char_callback(ctx, [](const char *s, void *ud) {
            *static_cast<std::string *>(ud) += s;
        }, &out);
        cw_demod_feed_audio_48k(ctx, audio.data(), static_cast<int>(audio.size()));
        cw_demod_destroy(ctx);

        printf("  Wabun RX: \"%s\"\n", out.c_str());
        if (out.find("イロハ") == std::string::npos) {
            printf("  FAIL!\n\n");
            return false;
        }
    }

    printf("  PASS!\n\n");
    return true;
}

// ===== Test 4: FT8 (2 simultaneous signals with AWGN) =====

static void add_ft8_signal(
    std::vector<float> &audio,
    const char *text,
    double f0_hz,
    double start_sec,
    double amp
) {
    ftx_message_t msg{};
    ftx_message_init(&msg);
    ftx_message_rc_t rc = ftx_message_encode(&msg, nullptr, text);
    if (rc != FTX_MESSAGE_RC_OK) {
        printf("  ERROR encoding FT8 text '%s' (rc=%d)\n", text, rc);
        return;
    }
    uint8_t tones[FT8_NN]{};
    ft8_encode(msg.payload, tones);

    const double sym_dur = 0.160;
    const double tone_sp = 6.25;
    double ph = 0.0;
    size_t i0 = static_cast<size_t>(std::max(0.0, start_sec) * AUDIO_FS);
    size_t sym_n = static_cast<size_t>(sym_dur * AUDIO_FS);
    for (int s = 0; s < FT8_NN; ++s) {
        double f = f0_hz + tones[s] * tone_sp;
        double dphi = TWO_PI * f / AUDIO_FS;
        for (size_t k = 0; k < sym_n; ++k) {
            size_t idx = i0 + s * sym_n + k;
            if (idx >= audio.size()) break;
            double env = 1.0;
            if (s == 0 && k < 240) env = k / 240.0;
            if (s == FT8_NN - 1 && sym_n - k < 240) env = (sym_n - k) / 240.0;
            ph += dphi;
            audio[idx] += static_cast<float>(amp * env * std::sin(ph));
        }
    }
}

static bool test_ft8() {
    printf("=== Test 4: FT8 Dual-Signal Decode (-10 dB SNR) ===\n");
    std::vector<float> audio(static_cast<size_t>(AUDIO_FS * 15.0), 0.0f);

    // Reference noise std = 0.35 across 24 kHz Nyquist => in 2500 Hz BW: sigma_2500 = 0.35 * sqrt(2500/24000) = 0.113
    // Tone amplitude 0.05 (RMS = 0.0354) => SNR_2500 = 20*log10(0.0354/0.113) = -10.1 dB
    std::mt19937 rng(2026);
    std::normal_distribution<float> gauss(0.0f, 0.35f);
    for (float &x : audio) x = gauss(rng);

    add_ft8_signal(audio, "CQ JA1ABC PM95", 1200.0, 0.9, 0.055);
    add_ft8_signal(audio, "JA1ABC W1AW -08", 1850.0, 0.2, 0.055);

    Ft8DemodContext *ctx = ft8_demod_create();
    std::vector<Ft8Message> decoded;
    ft8_demod_set_callback(ctx, [](const Ft8Message *m, void *ud) {
        static_cast<std::vector<Ft8Message> *>(ud)->push_back(*m);
    }, &decoded);

    const int chunk = 1024;
    for (size_t off = 0; off < audio.size(); off += chunk) {
        int n = static_cast<int>(std::min<size_t>(chunk, audio.size() - off));
        double utc = 1700000010.0 + static_cast<double>(off) / AUDIO_FS;
        // Keep inside single slot
        ft8_demod_feed_audio_48k(ctx, audio.data() + off, n, 1700000010.0);
        (void)utc;
    }
    ft8_demod_force_decode_now(ctx, 1700000010.0);
    ft8_demod_destroy(ctx);

    bool found1 = false, found2 = false;
    for (const auto &m : decoded) {
        printf("  FT8 RX: %+5.1f dB  DT=%+4.2fs  %.1f Hz  \"%s\"\n",
               m.snr_db, m.dt_sec, m.freq_hz, m.text);
        if (std::string(m.text) == "CQ JA1ABC PM95") found1 = true;
        if (std::string(m.text) == "JA1ABC W1AW -08") found2 = true;
    }
    bool pass = found1 && found2;
    printf(pass ? "  PASS!\n\n" : "  FAIL!\n\n");
    return pass;
}

} // namespace

int main() {
    bool ok1 = test_aprs();
    bool ok2 = test_dprs();
    bool ok3 = test_cw();
    bool ok4 = test_ft8();
    printf("SUMMARY: APRS=%s DPRS=%s CW=%s FT8=%s\n",
           ok1 ? "PASS" : "FAIL",
           ok2 ? "PASS" : "FAIL",
           ok3 ? "PASS" : "FAIL",
           ok4 ? "PASS" : "FAIL");
    return (ok1 && ok2 && ok3 && ok4) ? 0 : 1;
}
