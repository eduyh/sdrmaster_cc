#include "include/dcr_demod.h"
#include "include/mbe_loader.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <complex>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

using Complex = std::complex<float>;
constexpr double TWO_PI = 6.28318530717958647692;
constexpr double INTERM_FS = 256000.0;
constexpr double SYMBOL_FS = 48000.0; // exact 20.0 samples/symbol @ 2400 baud
constexpr int SPS = 20;
constexpr int FRAME_BITS = 384;
constexpr int FRAME_SYMS = 192;
constexpr int FSW_BITS = 20;
constexpr int FSW_SYMS = 10;
constexpr int LOCK_HOLD_SAMPLES = 48000; // ~1.0s

// ARIB STD-T98 / NXDN48 20-bit Frame Sync Word (10 symbols):
// Symbols: -3, +1, -3, +3, -3, -3, +3, +3, -1, +3
// Dibits:  11, 00, 11, 01, 11, 11, 01, 01, 10, 01 -> 0xCDF59
constexpr uint32_t DCR_FSW_NORM = 0xCDF59u;
// Inverted polarity swaps +3<->-3 (01<->11) and +1<->-1 (00<->10), i.e. XOR 0xAAAAA
constexpr uint32_t DCR_FSW_INV  = 0xCDF59u ^ 0xAAAAAu; // 0x675F3
constexpr uint32_t DCR_FSW_MASK = 0xFFFFFu;

// PN9 whitening LFSR (NXDN / ARIB STD-T98): x^9 + x^4 + 1, seed 0x0E4
constexpr uint16_t PN9_SEED = 0x0E4u;

// Standard NXDN/ARIB STD-T98 SACCH rate-1/2 K=5 convolutional code (G1=0x19, G2=0x17)
// Puncture positions (0-based in 72-bit coded stream -> 60 transmitted bits)
// 12 positions punctured (every 6th position pattern keeping 5/6 -> 60 bits)
constexpr int SACCH_CODED_LEN = 72;
constexpr int SACCH_INFO_BITS = 32; // 26 data + 6 CRC-6
constexpr int SACCH_TOTAL_BITS = 36; // 32 + 4 tail zeros
constexpr uint8_t CONV_G1 = 0x19u; // 11001
constexpr uint8_t CONV_G2 = 0x17u; // 10111

// Standard 12 punctured positions in the 72-bit rate-1/2 stream (leaving 60 bits)
// Matches ARIB STD-T98 / NXDN SACCH puncturing table (5 of every 6 bits transmitted)
static constexpr bool sacch_is_punctured(int pos) {
    // Pattern repeats every 12 coded bits: drop positions 5 and 11 (2 per 12 = 12 per 72)
    int r = pos % 12;
    return (r == 5 || r == 11);
}

static inline int popcount32(uint32_t x) { return __builtin_popcount(x); }
static inline uint8_t parity5(uint8_t x) {
    x ^= x >> 4;
    x ^= x >> 2;
    x ^= x >> 1;
    return x & 1u;
}

// CRC-6 for SACCH: poly = x^6 + x^5 + x^2 + x + 1 (0x27), init 0x3F over 26 bits
static uint8_t sacch_crc6(const uint8_t bits26[26]) {
    uint8_t crc = 0x3Fu;
    for (int i = 0; i < 26; ++i) {
        uint8_t fb = ((crc >> 5) ^ (bits26[i] & 1u)) & 1u;
        crc = static_cast<uint8_t>((crc << 1) & 0x3Fu);
        if (fb) crc ^= 0x27u;
    }
    return crc & 0x3Fu;
}

// PN9 descrambler applied to frame bits [20..383]
static void pn9_scramble_frame_bits(uint8_t bits384[FRAME_BITS]) {
    uint16_t sr = PN9_SEED;
    for (int i = FSW_BITS; i < FRAME_BITS; ++i) {
        uint8_t out = static_cast<uint8_t>((sr >> 8) & 1u);
        uint8_t fb = static_cast<uint8_t>(((sr >> 8) ^ (sr >> 4)) & 1u);
        sr = static_cast<uint16_t>(((sr << 1) | fb) & 0x1FFu);
        bits384[i] ^= out;
    }
}

// De-interleave 60-bit SACCH (12 x 5 matrix)
static void sacch_deinterleave(const uint8_t in60[60], uint8_t out60[60]) {
    // Transmitter writes row-major (5 rows x 12 cols) and reads column-major (12 cols x 5 rows)
    // So receiver places incoming in[idx] back into row-major order.
    int idx = 0;
    for (int c = 0; c < 12; ++c) {
        for (int r = 0; r < 5; ++r) {
            out60[r * 12 + c] = in60[idx++];
        }
    }
}

// Soft/hard Viterbi decoder for K=5 (16 states), G1=0x19, G2=0x17, punctured 60->72 bits -> 32 bits
static void sacch_viterbi_decode(const uint8_t rx60[60], uint8_t out32[SACCH_INFO_BITS]) {
    // Expand 60 received bits into 72 soft/erasure metrics (-1 = bit 0, +1 = bit 1, 0 = erasure)
    int8_t sym72[SACCH_CODED_LEN]{};
    int k = 0;
    for (int p = 0; p < SACCH_CODED_LEN; ++p) {
        if (sacch_is_punctured(p)) {
            sym72[p] = 0; // erasure
        } else {
            sym72[p] = rx60[k++] ? 1 : -1;
        }
    }

    constexpr int STATES = 16;
    constexpr int INF = 100000;
    int pm[STATES];
    int pm_next[STATES];
    uint8_t prev_state[SACCH_TOTAL_BITS][STATES]{};
    uint8_t prev_bit[SACCH_TOTAL_BITS][STATES]{};

    for (int s = 0; s < STATES; ++s) pm[s] = INF;
    pm[0] = 0;

    for (int t = 0; t < SACCH_TOTAL_BITS; ++t) {
        for (int s = 0; s < STATES; ++s) pm_next[s] = INF;
        const int8_t s0 = sym72[2 * t];
        const int8_t s1 = sym72[2 * t + 1];
        const int max_b = (t >= SACCH_INFO_BITS) ? 0 : 1; // 4 flush bits are 0

        for (int st = 0; st < STATES; ++st) {
            if (pm[st] >= INF) continue;
            for (int b = 0; b <= max_b; ++b) {
                uint8_t reg = static_cast<uint8_t>(((b & 1) << 4) | (st & 0x0F));
                uint8_t c0 = parity5(reg & CONV_G1);
                uint8_t c1 = parity5(reg & CONV_G2);
                int e0 = (s0 == 0) ? 0 : ((c0 ? 1 : -1) != s0 ? 1 : 0);
                int e1 = (s1 == 0) ? 0 : ((c1 ? 1 : -1) != s1 ? 1 : 0);
                int nst = (reg >> 1) & 0x0F;
                int cand = pm[st] + e0 + e1;
                if (cand < pm_next[nst]) {
                    pm_next[nst] = cand;
                    prev_state[t][nst] = static_cast<uint8_t>(st);
                    prev_bit[t][nst] = static_cast<uint8_t>(b);
                }
            }
        }
        std::memcpy(pm, pm_next, sizeof(pm));
    }

    int best = 0;
    for (int s = 1; s < STATES; ++s) {
        if (pm[s] < pm[best]) best = s;
    }

    uint8_t decoded[SACCH_TOTAL_BITS]{};
    int cur = best;
    for (int t = SACCH_TOTAL_BITS - 1; t >= 0; --t) {
        decoded[t] = prev_bit[t][cur];
        cur = prev_state[t][cur];
    }
    std::memcpy(out32, decoded, SACCH_INFO_BITS);
}

static uint32_t read_bits_msb(const uint8_t *bits, int offset, int count) {
    uint32_t v = 0;
    for (int i = 0; i < count; ++i) {
        v = (v << 1) | (bits[offset + i] & 1u);
    }
    return v;
}

template <typename T>
class FirFilter {
public:
    void design_lowpass(int taps, double cutoff_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(static_cast<size_t>(taps_), 0.0f);
        hist_.assign(static_cast<size_t>(taps_), T{});
        pos_ = 0;
        double fc = std::clamp(cutoff_hz / fs, 0.0005, 0.48);
        int mid = (taps_ - 1) / 2;
        double sum = 0.0;
        for (int i = 0; i < taps_; ++i) {
            double n = static_cast<double>(i - mid);
            double sinc = (n == 0.0) ? (2.0 * fc) : (std::sin(TWO_PI * fc * n) / (M_PI * n));
            double w = 0.42 - 0.5 * std::cos(TWO_PI * i / (taps_ - 1))
                            + 0.08 * std::cos(4.0 * M_PI * i / (taps_ - 1));
            coeffs_[static_cast<size_t>(i)] = static_cast<float>(sinc * w);
            sum += coeffs_[static_cast<size_t>(i)];
        }
        if (sum != 0.0) {
            for (float &c : coeffs_) c = static_cast<float>(c / sum);
        }
    }

    void design_rrc(int taps, double baud_hz, double fs, double alpha) {
        taps_ = std::max(5, taps | 1);
        coeffs_.assign(static_cast<size_t>(taps_), 0.0f);
        hist_.assign(static_cast<size_t>(taps_), T{});
        pos_ = 0;
        const int mid = (taps_ - 1) / 2;
        const double Ts = fs / baud_hz;
        double sum = 0.0;
        for (int i = 0; i < taps_; ++i) {
            double t = static_cast<double>(i - mid) / Ts;
            double h = 0.0;
            if (std::fabs(t) < 1e-8) {
                h = 1.0 - alpha + 4.0 * alpha / M_PI;
            } else if (alpha > 0.0 && std::fabs(std::fabs(t) - 1.0 / (4.0 * alpha)) < 1e-6) {
                double a = alpha / std::sqrt(2.0);
                h = a * ((1.0 + 2.0 / M_PI) * std::sin(M_PI / (4.0 * alpha)) +
                         (1.0 - 2.0 / M_PI) * std::cos(M_PI / (4.0 * alpha)));
            } else {
                double num = std::sin(M_PI * t * (1.0 - alpha)) +
                             4.0 * alpha * t * std::cos(M_PI * t * (1.0 + alpha));
                double den = M_PI * t * (1.0 - std::pow(4.0 * alpha * t, 2.0));
                h = num / den;
            }
            double w = 0.54 - 0.46 * std::cos(TWO_PI * i / (taps_ - 1));
            coeffs_[static_cast<size_t>(i)] = static_cast<float>(h * w);
            sum += coeffs_[static_cast<size_t>(i)];
        }
        if (sum != 0.0) {
            for (float &c : coeffs_) c = static_cast<float>(c / sum);
        }
    }

    void reset() {
        std::fill(hist_.begin(), hist_.end(), T{});
        pos_ = 0;
    }

    inline T process(const T &x) {
        hist_[static_cast<size_t>(pos_)] = x;
        if (++pos_ >= taps_) pos_ = 0;
        T acc{};
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[static_cast<size_t>(idx)] * coeffs_[static_cast<size_t>(k)];
            if (--idx < 0) idx = taps_ - 1;
        }
        return acc;
    }

private:
    int taps_ = 0;
    std::vector<float> coeffs_;
    std::vector<T> hist_;
    int pos_ = 0;
};

static inline uint8_t slice_4fsk_dibit(float sym) {
    // +3 -> 01, +1 -> 00, -1 -> 10, -3 -> 11
    if (sym >= 2.0f) return 0b01;
    if (sym >= 0.0f) return 0b00;
    if (sym >= -2.0f) return 0b10;
    return 0b11;
}

static inline float ideal_4fsk_level(uint8_t dibit) {
    switch (dibit & 3u) {
    case 0b01: return 3.0f;
    case 0b00: return 1.0f;
    case 0b10: return -1.0f;
    default:   return -3.0f;
    }
}

} // namespace

struct DcrDemodContext {
    std::mutex mutex;
    double sample_rate_hz = 2048000.0;
    double if_freq_hz = 250000.0;

    // Frontend oscillator & decimation
    double lo_phase = 0.0;
    double lo_inc = 0.0;
    Complex dec_sum{0.0f, 0.0f};
    int dec_count = 0;
    int dec_factor = 8;
    FirFilter<Complex> ch_lpf;
    FirFilter<float> rrc_filter;

    // 256 kHz -> 48 kHz resampler
    double resamp_pos = 0.0;
    double resamp_step = INTERM_FS / SYMBOL_FS;
    Complex prev_iq{1.0f, 0.0f};
    Complex prev_ch{0.0f, 0.0f};
    bool has_prev_ch = false;

    // Signal level
    double pwr_ema = 1e-9;
    float signal_dbfs = -90.0f;

    // FM discriminator & normalization
    float dc_ema = 0.0f;
    float peak_ema = 1050.0f;

    // 20-phase symbol slicer history
    std::array<uint32_t, SPS> shift_reg{};
    std::array<std::array<float, FSW_SYMS>, SPS> sym_hist{};
    std::array<int, SPS> sym_hist_pos{};
    int sample_mod = 0;

    // Frame collection state
    bool in_frame = false;
    bool frame_inverted = false;
    int frame_phase = 0;
    int frame_bit_pos = 0;
    uint8_t frame_bits[FRAME_BITS]{};

    // Superframe SACCH assembly (4 x 18 payload bits = 72 bits)
    uint8_t sf_buf[4][18]{};
    uint8_t sf_valid_mask = 0;

    // Lock / metadata state
    int lock_hold = 0;
    int voice_hold = 0;
    DcrStatus status{};
    uint16_t last_event_uc = 0xFFFF;
    uint8_t last_event_cipher = 0xFF;
    uint8_t last_event_msg = 0xFF;
    uint32_t last_event_src = 0;
    uint32_t last_event_dst = 0;

    // Optional external libmbe voice synthesis
    sdrmaster::MbeSynthSession mbe;
    float prev_8k = 0.0f;
    float dc_audio_x = 0.0f;
    float dc_audio_y = 0.0f;

    // Callbacks
    DcrAudioCallback audio_cb = nullptr;
    DcrEventCallback event_cb = nullptr;
    void *userdata = nullptr;

    std::atomic<bool> voice_active_atomic{false};

    DcrDemodContext() {
        ch_lpf.design_lowpass(65, 3600.0, INTERM_FS);
        rrc_filter.design_rrc(81, 2400.0, SYMBOL_FS, 0.2);
        status.user_code = 0xFFFF;
        status.signal_dbfs = -90.0f;
        update_lo();
    }

    void update_lo() {
        lo_inc = -TWO_PI * if_freq_hz / sample_rate_hz;
        dec_factor = std::max(1, static_cast<int>(std::lround(sample_rate_hz / INTERM_FS)));
        double interm_actual = sample_rate_hz / static_cast<double>(dec_factor);
        resamp_step = interm_actual / SYMBOL_FS;
    }

    void reset_state() {
        lo_phase = 0.0;
        dec_sum = {0.0f, 0.0f};
        dec_count = 0;
        resamp_pos = 0.0;
        prev_iq = {1.0f, 0.0f};
        prev_ch = {0.0f, 0.0f};
        has_prev_ch = false;
        ch_lpf.reset();
        rrc_filter.reset();
        pwr_ema = 1e-9;
        signal_dbfs = -90.0f;
        dc_ema = 0.0f;
        peak_ema = 1050.0f;
        shift_reg.fill(0);
        for (auto &a : sym_hist) a.fill(0.0f);
        sym_hist_pos.fill(0);
        sample_mod = 0;
        in_frame = false;
        frame_inverted = false;
        frame_phase = 0;
        frame_bit_pos = 0;
        std::memset(frame_bits, 0, sizeof(frame_bits));
        std::memset(sf_buf, 0, sizeof(sf_buf));
        sf_valid_mask = 0;
        lock_hold = 0;
        voice_hold = 0;
        std::memset(&status, 0, sizeof(status));
        status.user_code = 0xFFFF;
        status.signal_dbfs = -90.0f;
        status.mbe_available = mbe_loader_is_available();
        last_event_uc = 0xFFFF;
        last_event_cipher = 0xFF;
        last_event_msg = 0xFF;
        last_event_src = 0;
        last_event_dst = 0;
        mbe.reset();
        prev_8k = 0.0f;
        dc_audio_x = 0.0f;
        dc_audio_y = 0.0f;
        voice_active_atomic.store(false);
    }

    void emit_event(const char *summary) {
        if (!event_cb) return;
        DcrEvent ev{};
        ev.user_code = status.user_code;
        ev.call_type = status.call_type;
        ev.cipher_type = status.cipher_type;
        ev.message_type = status.message_type;
        ev.src_id = status.src_id;
        ev.dst_id = status.dst_id;
        ev.rssi_dbfs = signal_dbfs;
        std::strncpy(ev.summary, summary, sizeof(ev.summary) - 1);
        ev.summary[sizeof(ev.summary) - 1] = '\0';
        event_cb(&ev, userdata);
    }

    void parse_layer3(const uint8_t *l3_bits, int avail_bits) {
        if (avail_bits < 24) return;
        // ARIB STD-T98 / NXDN Layer-3 common call metadata:
        // byte 0: message type (0x01=VCALL, 0x08=TX_REL, 0x09=DATA, 0x0F=IDLE)
        // byte 1: [7:6] call_type, [5:4] cipher_type (0=Plain, 1=Scrambler15), [3:0] options
        // byte 2..3 (if present): src_id (16-bit) or extended UC/call fields
        // byte 4..5 (if present): dst_id (16-bit)
        uint8_t msg = static_cast<uint8_t>(read_bits_msb(l3_bits, 0, 8));
        uint8_t flags = static_cast<uint8_t>(read_bits_msb(l3_bits, 8, 8));
        uint8_t call_type_raw = static_cast<uint8_t>((flags >> 6) & 0x03u);
        uint8_t cipher_raw = static_cast<uint8_t>((flags >> 4) & 0x03u);

        uint16_t uc = status.user_code;
        if (avail_bits >= 25) {
            // 9-bit UC (0..511) packed in bits [16..24]
            uint16_t parsed_uc = static_cast<uint16_t>(read_bits_msb(l3_bits, 16, 9));
            if (parsed_uc <= 511) uc = parsed_uc;
        }
        uint32_t src_id = (avail_bits >= 41) ? read_bits_msb(l3_bits, 25, 16) : status.src_id;
        uint32_t dst_id = (avail_bits >= 57) ? read_bits_msb(l3_bits, 41, 16) : status.dst_id;

        uint8_t call_type = 0;
        switch (call_type_raw) {
        case 0: call_type = 1; break; // Group / All
        case 1: call_type = 2; break; // Individual
        case 2: call_type = 3; break; // Data
        default: call_type = 0; break;
        }

        status.message_type = msg;
        status.call_type = call_type;
        status.cipher_type = cipher_raw;
        status.is_encrypted = (cipher_raw != 0);
        status.user_code = uc;
        status.src_id = src_id;
        status.dst_id = dst_id;

        bool changed = (uc != last_event_uc) ||
                       (cipher_raw != last_event_cipher) ||
                       (msg != last_event_msg) ||
                       (src_id != last_event_src) ||
                       (dst_id != last_event_dst);
        if (changed) {
            last_event_uc = uc;
            last_event_cipher = cipher_raw;
            last_event_msg = msg;
            last_event_src = src_id;
            last_event_dst = dst_id;

            const char *msg_lbl = (msg == 0x01) ? "通話" :
                                  (msg == 0x08) ? "通話終了" :
                                  (msg == 0x09) ? "データ" : "制御";
            const char *cip_lbl = (cipher_raw == 0) ? "平文" :
                                  (cipher_raw == 1) ? "秘話ON" : "暗号";
            char buf[96]{};
            if (uc <= 511) {
                std::snprintf(buf, sizeof(buf), "%s UC:%03u [%s]", msg_lbl, static_cast<unsigned>(uc), cip_lbl);
            } else {
                std::snprintf(buf, sizeof(buf), "%s UC:--- [%s]", msg_lbl, cip_lbl);
            }
            emit_event(buf);
        }
    }

    void decode_and_emit_voice(const uint8_t vch72[72]) {
        status.voice_frames++;
        // Strictly mute when encrypted / privacy mode is active or libmbe is unavailable.
        if (status.is_encrypted || !mbe_loader_is_available()) {
            status.voice_active = false;
            voice_active_atomic.store(false);
            return;
        }
        status.mbe_available = true;
        float pcm8k[160]{};
        if (!mbe.decode_ambe3600x2450_72(vch72, pcm8k)) {
            status.voice_active = false;
            voice_active_atomic.store(false);
            return;
        }
        status.voice_active = true;
        voice_active_atomic.store(true);
        voice_hold = 12000; // ~250ms hold

        if (!audio_cb) return;
        float stereo48k[160 * 6 * 2];
        int out_idx = 0;
        for (int i = 0; i < 160; ++i) {
            float cur = pcm8k[i];
            for (int k = 1; k <= 6; ++k) {
                float t = static_cast<float>(k) / 6.0f;
                float s = prev_8k + (cur - prev_8k) * t;
                // Gentle DC blocker
                float y = s - dc_audio_x + 0.995f * dc_audio_y;
                dc_audio_x = s;
                dc_audio_y = y;
                y = std::clamp(y * 1.4f, -0.98f, 0.98f);
                stereo48k[out_idx++] = y;
                stereo48k[out_idx++] = y;
            }
            prev_8k = cur;
        }
        audio_cb(stereo48k, 160 * 6, userdata);
    }

    void process_complete_frame() {
        // Invert polarity on dibit MSB if inverted sync matched
        if (frame_inverted) {
            for (int i = FSW_BITS; i < FRAME_BITS; i += 2) {
                frame_bits[i] ^= 1u;
            }
        }
        // PN9 descramble bits [20..383]
        pn9_scramble_frame_bits(frame_bits);

        status.locked = true;
        status.polarity_inverted = frame_inverted;
        status.frames_synced++;
        lock_hold = LOCK_HOLD_SAMPLES;

        // Parse LICH / RICH (bits [20..35], 8 dibits -> take MSB of each dibit)
        uint8_t lich = 0;
        for (int k = 0; k < 8; ++k) {
            lich = static_cast<uint8_t>((lich << 1) | (frame_bits[20 + 2 * k] & 1u));
        }
        status.lich_raw = lich;
        bool lich_ok = (popcount32(lich) % 2) == 0;
        uint8_t func_ch = lich_ok ? static_cast<uint8_t>((lich >> 3) & 0x03u) : 0x02u;
        uint8_t option = lich_ok ? static_cast<uint8_t>((lich >> 1) & 0x03u) : 0x03u;

        // Decode SACCH (bits [36..95], 60 bits)
        uint8_t sacch_deint[60]{};
        sacch_deinterleave(frame_bits + 36, sacch_deint);
        uint8_t sacch_bits[SACCH_INFO_BITS]{};
        sacch_viterbi_decode(sacch_deint, sacch_bits);
        uint8_t crc_calc = sacch_crc6(sacch_bits);
        uint8_t crc_rx = static_cast<uint8_t>(read_bits_msb(sacch_bits, 26, 6));

        if (crc_calc == crc_rx) {
            status.sacch_ok++;
            uint8_t sr = static_cast<uint8_t>(read_bits_msb(sacch_bits, 0, 2)); // 0..3
            // 18 payload bits at [8..25]
            if (func_ch == 0x00) {
                // Non-superframe SACCH (26 bits: header + inline metadata)
                parse_layer3(sacch_bits + 2, 24);
            } else {
                // Superframe SACCH: assemble 4 x 18 = 72 bits (sr counts 3 -> 0)
                int idx = 3 - static_cast<int>(sr & 3u);
                std::memcpy(sf_buf[idx], sacch_bits + 8, 18);
                sf_valid_mask |= static_cast<uint8_t>(1u << idx);
                if ((sf_valid_mask & 0x0Fu) == 0x0Fu) {
                    uint8_t l3[72]{};
                    for (int p = 0; p < 4; ++p) {
                        std::memcpy(l3 + p * 18, sf_buf[p], 18);
                    }
                    parse_layer3(l3, 72);
                    sf_valid_mask = 0;
                }
            }
        }

        // Process 4 x 72-bit VCH slots (bits [96..383]) when voice channel is not stolen by FACCH
        bool vch12_voice = (func_ch == 0x02) && ((option & 0x02u) != 0);
        bool vch34_voice = (func_ch == 0x02) && ((option & 0x01u) != 0);
        if (vch12_voice) {
            decode_and_emit_voice(frame_bits + 96);
            decode_and_emit_voice(frame_bits + 168);
        }
        if (vch34_voice) {
            decode_and_emit_voice(frame_bits + 240);
            decode_and_emit_voice(frame_bits + 312);
        }
    }

    void process_symbol_48k(float sym_norm, int phase) {
        if (in_frame) {
            if (phase != frame_phase) return;
            uint8_t d = slice_4fsk_dibit(sym_norm);
            frame_bits[frame_bit_pos++] = (d >> 1) & 1u;
            frame_bits[frame_bit_pos++] = d & 1u;
            if (frame_bit_pos >= FRAME_BITS) {
                process_complete_frame();
                in_frame = false;
                frame_bit_pos = 0;
                shift_reg.fill(0);
                for (auto &a : sym_hist) a.fill(0.0f);
                sym_hist_pos.fill(0);
            }
            return;
        }

        uint8_t d = slice_4fsk_dibit(sym_norm);
        uint32_t reg = ((shift_reg[static_cast<size_t>(phase)] << 2) | d) & DCR_FSW_MASK;
        shift_reg[static_cast<size_t>(phase)] = reg;

        int hp = sym_hist_pos[static_cast<size_t>(phase)];
        sym_hist[static_cast<size_t>(phase)][static_cast<size_t>(hp)] = sym_norm;
        sym_hist_pos[static_cast<size_t>(phase)] = (hp + 1) % FSW_SYMS;

        int dist_norm = popcount32(reg ^ DCR_FSW_NORM);
        int dist_inv  = popcount32(reg ^ DCR_FSW_INV);
        bool match_norm = (dist_norm <= 2);
        bool match_inv  = (dist_inv <= 2 && dist_inv < dist_norm);
        if (!match_norm && !match_inv) return;

        // Verify soft correlation against ideal ±3/±1 levels to suppress noise false locks
        uint32_t ref = match_inv ? DCR_FSW_INV : DCR_FSW_NORM;
        float corr = 0.0f;
        float energy = 0.0f;
        int start = sym_hist_pos[static_cast<size_t>(phase)];
        for (int i = 0; i < FSW_SYMS; ++i) {
            float s = sym_hist[static_cast<size_t>(phase)][static_cast<size_t>((start + i) % FSW_SYMS)];
            uint8_t rd = static_cast<uint8_t>((ref >> (18 - 2 * i)) & 3u);
            float ideal = ideal_4fsk_level(rd);
            corr += s * ideal;
            energy += s * s;
        }
        // Ideal energy of FSW symbols is 5*(9) + 3*(9) + 2*(1) = 74
        if (energy < 10.0f || corr < 0.65f * std::sqrt(energy * 74.0f)) return;

        in_frame = true;
        frame_inverted = match_inv;
        frame_phase = phase;
        frame_bit_pos = 0;
        for (int i = 0; i < FSW_BITS; ++i) {
            frame_bits[frame_bit_pos++] = static_cast<uint8_t>((reg >> (19 - i)) & 1u);
        }
    }

    void process_48k_sample(const Complex &ch) {
        if (lock_hold > 0 && --lock_hold == 0) {
            status.locked = false;
        }
        if (voice_hold > 0 && --voice_hold == 0) {
            status.voice_active = false;
            voice_active_atomic.store(false);
        }

        if (!has_prev_ch) {
            prev_ch = ch;
            has_prev_ch = true;
            return;
        }
        Complex prod = ch * std::conj(prev_ch);
        prev_ch = ch;
        float freq_hz = std::atan2(prod.imag(), prod.real()) * static_cast<float>(SYMBOL_FS / TWO_PI);

        // Matched RRC filter @ 2400 baud
        float filt = rrc_filter.process(freq_hz);

        // Gentle DC / CFO tracking and deviation AGC toward ±3.0
        dc_ema += 0.0005f * (filt - dc_ema);
        float centered = filt - dc_ema;
        float mag = std::fabs(centered);
        if (mag > peak_ema) {
            peak_ema += 0.02f * (mag - peak_ema);
        } else {
            peak_ema += 0.0002f * (mag - peak_ema);
        }
        float norm_scale = 3.0f / std::max(300.0f, std::min(4000.0f, peak_ema));
        float sym_norm = centered * norm_scale;

        int phase = sample_mod;
        sample_mod = (sample_mod + 1) % SPS;
        process_symbol_48k(sym_norm, phase);
    }

    void feed_iq(const uint8_t *iq, size_t byte_len) {
        size_t pairs = byte_len / 2;
        for (size_t i = 0; i < pairs; ++i) {
            float re = (static_cast<float>(iq[2 * i]) - 127.5f) * (1.0f / 127.5f);
            float im = (static_cast<float>(iq[2 * i + 1]) - 127.5f) * (1.0f / 127.5f);
            pwr_ema += 0.001 * (static_cast<double>(re * re + im * im) - pwr_ema);

            Complex mixed(
                re * static_cast<float>(std::cos(lo_phase)) - im * static_cast<float>(std::sin(lo_phase)),
                re * static_cast<float>(std::sin(lo_phase)) + im * static_cast<float>(std::cos(lo_phase))
            );
            lo_phase += lo_inc;
            if (lo_phase > M_PI) lo_phase -= TWO_PI;
            else if (lo_phase < -M_PI) lo_phase += TWO_PI;

            dec_sum += mixed;
            if (++dec_count >= dec_factor) {
                Complex d = dec_sum * (1.0f / static_cast<float>(dec_factor));
                dec_sum = {0.0f, 0.0f};
                dec_count = 0;

                Complex filtered = ch_lpf.process(d);
                while (resamp_pos < 1.0) {
                    float t = static_cast<float>(std::clamp(resamp_pos, 0.0, 1.0));
                    Complex s = prev_iq + (filtered - prev_iq) * t;
                    process_48k_sample(s);
                    resamp_pos += resamp_step;
                }
                resamp_pos -= 1.0;
                prev_iq = filtered;
            }
        }
        signal_dbfs = static_cast<float>(10.0 * std::log10(std::max(1e-9, pwr_ema)));
        status.signal_dbfs = signal_dbfs;
        status.mbe_available = mbe_loader_is_available();
    }
};

extern "C" {

DcrDemodContext *dcr_demod_create(void) {
    return new DcrDemodContext();
}

void dcr_demod_destroy(DcrDemodContext *ctx) {
    delete ctx;
}

void dcr_demod_reset(DcrDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
}

void dcr_demod_configure(DcrDemodContext *ctx, double sample_rate_hz, double if_freq_hz) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->sample_rate_hz = (sample_rate_hz > 100000.0) ? sample_rate_hz : 2048000.0;
    ctx->if_freq_hz = if_freq_hz;
    ctx->update_lo();
    ctx->reset_state();
}

void dcr_demod_set_callbacks(
    DcrDemodContext *ctx,
    DcrAudioCallback audio_cb,
    DcrEventCallback event_cb,
    void *userdata
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->audio_cb = audio_cb;
    ctx->event_cb = event_cb;
    ctx->userdata = userdata;
}

void dcr_demod_feed_iq_u8(DcrDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->feed_iq(iq, byte_len);
}

void dcr_demod_get_status(DcrDemodContext *ctx, DcrStatus *out) {
    if (!ctx || !out) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    *out = ctx->status;
}

bool dcr_demod_is_voice_active(DcrDemodContext *ctx) {
    if (!ctx) return false;
    return ctx->voice_active_atomic.load();
}

} // extern "C"
