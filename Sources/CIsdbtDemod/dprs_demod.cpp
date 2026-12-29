#include "include/dprs_demod.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

using Complex = std::complex<float>;
constexpr double TWO_PI = 6.28318530717958647692;
constexpr double INTERM_FS = 256000.0;
constexpr double SYMBOL_FS = 48000.0; // 10.0 samples per 4800 bps bit
constexpr double BIT_RATE = 4800.0;
constexpr int SPEC_FFT = 256;

// D-STAR Radio Header 15-bit Frame Sync (MSB first on air: 111011001010000 = 0x7650)
constexpr uint16_t DSTAR_FRAME_SYNC = 0x7650u;
// D-STAR Slow Data Sync bytes (transmitted unscrambled on frame 0 of every 21-frame superframe)
constexpr uint8_t DSTAR_SYNC_B0 = 0x55u;
constexpr uint8_t DSTAR_SYNC_B1 = 0x2Du;
constexpr uint8_t DSTAR_SYNC_B2 = 0x16u;
// D-STAR Slow Data Scrambler mask
constexpr uint8_t DSTAR_SCRAMBLE[3] = {0x70u, 0x4Fu, 0x93u};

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

    void reset() {
        std::fill(hist_.begin(), hist_.end(), T{});
        pos_ = 0;
    }

    inline void push(const T &x) {
        hist_[static_cast<size_t>(pos_)] = x;
        if (++pos_ >= taps_) pos_ = 0;
    }

    inline T compute() const {
        T acc{};
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[static_cast<size_t>(idx)] * coeffs_[static_cast<size_t>(k)];
            if (--idx < 0) idx = taps_ - 1;
        }
        return acc;
    }

    inline T process(const T &x) {
        push(x);
        return compute();
    }

private:
    int taps_ = 0;
    std::vector<float> coeffs_;
    std::vector<T> hist_;
    int pos_ = 0;
};

static uint16_t dstar_crc16(const uint8_t *data, size_t len) {
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        for (int b = 0; b < 8; ++b) {
            if (crc & 1u) {
                crc = static_cast<uint16_t>((crc >> 1) ^ 0x8408u);
            } else {
                crc >>= 1;
            }
        }
    }
    return static_cast<uint16_t>(crc ^ 0xFFFFu);
}

static inline int popcount32(uint32_t x) {
    return __builtin_popcount(x);
}

// Compute 24-bit LSB-first stream pattern for bytes {0x55, 0x2D, 0x16}
static constexpr uint32_t build_data_sync_lsb_pattern() {
    uint32_t p = 0;
    const uint8_t bytes[3] = {DSTAR_SYNC_B0, DSTAR_SYNC_B1, DSTAR_SYNC_B2};
    for (int bi = 0; bi < 3; ++bi) {
        for (int bit = 0; bit < 8; ++bit) {
            p = (p << 1) | ((bytes[bi] >> bit) & 1u);
        }
    }
    return p;
}

constexpr uint32_t DATA_SYNC_PAT_24 = build_data_sync_lsb_pattern();

static void copy_trimmed_ascii(char *dst, size_t dst_size, const uint8_t *src, size_t n) {
    size_t out_n = std::min(n, dst_size - 1);
    for (size_t i = 0; i < out_n; ++i) {
        uint8_t c = src[i];
        dst[i] = (c >= 0x20 && c <= 0x7E) ? static_cast<char>(c) : ' ';
    }
    while (out_n > 0 && dst[out_n - 1] == ' ') out_n--;
    dst[out_n] = '\0';
}

// Soft-decision K=3 rate-1/2 Viterbi decoder for D-STAR 660 coded bits -> 328 header bits + 2 tail bits
// Generator polynomials: G1 = 1 + D + D^2, G2 = 1 + D^2
static void viterbi_decode_dstar_header(const float coded_soft[660], uint8_t out_bytes[41]) {
    constexpr int NUM_STEPS = 330; // 328 data + 2 tail
    constexpr int NUM_STATES = 4;
    std::array<float, NUM_STATES> pm{};
    std::array<float, NUM_STATES> next_pm{};
    pm.fill(-1e9f);
    pm[0] = 0.0f;

    uint8_t traceback[NUM_STEPS][NUM_STATES]{};

    for (int t = 0; t < NUM_STEPS; ++t) {
        float s0 = coded_soft[t * 2];     // +1 => bit 1, -1 => bit 0
        float s1 = coded_soft[t * 2 + 1];
        next_pm.fill(-1e9f);

        for (int state = 0; state < NUM_STATES; ++state) {
            if (pm[static_cast<size_t>(state)] < -1e8f) continue;
            int d1 = state & 1;
            int d2 = (state >> 1) & 1;
            int max_b = (t >= 328) ? 0 : 1; // 2 zero tail bits
            for (int b = 0; b <= max_b; ++b) {
                int p1 = b ^ d1 ^ d2; // G1 = 1 + D + D^2
                int p2 = b ^ d2;      // G2 = 1 + D^2
                float metric = (p1 ? s0 : -s0) + (p2 ? s1 : -s1);
                int next_state = ((state << 1) | b) & 3;
                float cand = pm[static_cast<size_t>(state)] + metric;
                if (cand > next_pm[static_cast<size_t>(next_state)]) {
                    next_pm[static_cast<size_t>(next_state)] = cand;
                    traceback[t][next_state] = static_cast<uint8_t>((state << 1) | b);
                }
            }
        }
        pm = next_pm;
    }

    std::array<uint8_t, NUM_STEPS> bits{};
    int state = 0; // terminated at 0
    for (int t = NUM_STEPS - 1; t >= 0; --t) {
        uint8_t entry = traceback[t][state];
        bits[static_cast<size_t>(t)] = entry & 1u;
        state = (entry >> 1) & 3;
    }

    std::memset(out_bytes, 0, 41);
    for (int i = 0; i < 328; ++i) {
        if (bits[static_cast<size_t>(i)]) {
            out_bytes[i / 8] |= static_cast<uint8_t>(1u << (i % 8));
        }
    }
}

static bool parse_dstar_header(const uint8_t hdr[41], float rssi, DprsHeaderInfo &out) {
    uint16_t calc = dstar_crc16(hdr, 39);
    uint16_t rx = static_cast<uint16_t>(hdr[39]) | (static_cast<uint16_t>(hdr[40]) << 8);
    if (calc != rx) return false;
    std::memset(&out, 0, sizeof(out));
    out.flags[0] = hdr[0];
    out.flags[1] = hdr[1];
    out.flags[2] = hdr[2];
    copy_trimmed_ascii(out.rpt2, sizeof(out.rpt2), hdr + 3, 8);
    copy_trimmed_ascii(out.rpt1, sizeof(out.rpt1), hdr + 11, 8);
    copy_trimmed_ascii(out.your_call, sizeof(out.your_call), hdr + 19, 8);
    copy_trimmed_ascii(out.my_call, sizeof(out.my_call), hdr + 27, 8);
    copy_trimmed_ascii(out.my_ext, sizeof(out.my_ext), hdr + 35, 4);
    out.rssi_dbfs = rssi;
    return true;
}

struct DstarBranch {
    float polarity = 1.0f;

    // Header acquisition
    uint32_t sync_sr = 0;
    uint32_t sync24_sr = 0;
    int bits_seen = 0;
    bool collecting_hdr = false;
    std::array<float, 660> hdr_soft{};
    int hdr_pos = 0;

    // DV frame stream (96 bits = 72 voice + 24 slow-data)
    bool dv_locked = false;
    int dv_bit_pos = 0;
    int dv_frame_idx = 0; // 0 = sync frame, 1..20 = scrambled slow data
    int sync_misses = 0;
    uint8_t cur_slow[3]{};

    // Mini-frame assembly (pairs of 3-byte slow data blocks)
    bool have_first_slow = false;
    uint8_t mini[6]{};

    // 20-byte short message (0x4x)
    uint8_t msg20[20]{};
    uint8_t msg_mask = 0;

    // Header repeat (0x5x)
    uint8_t rep_hdr[41]{};
    int rep_pos = 0;

    // Stats
    uint64_t headers_ok = 0;
    uint64_t headers_crc_err = 0;
    uint64_t slow_frames_ok = 0;

    void reset() {
        sync_sr = 0;
        sync24_sr = 0;
        bits_seen = 0;
        collecting_hdr = false;
        hdr_pos = 0;
        dv_locked = false;
        dv_bit_pos = 0;
        dv_frame_idx = 0;
        sync_misses = 0;
        have_first_slow = false;
        msg_mask = 0;
        rep_pos = 0;
    }

    int count_alt_bits_before_sync15() const {
        // Check bits [26..15] of sync_sr (12 bits immediately preceding 15-bit frame sync)
        uint32_t pre = (sync_sr >> 15) & 0xFFFu;
        int alt = 0;
        for (int i = 0; i < 11; ++i) {
            if (((pre >> i) & 1u) != ((pre >> (i + 1)) & 1u)) alt++;
        }
        return alt;
    }

    template <typename HdrFn, typename SlowFn>
    void handle_mini_frame(float rssi, HdrFn &&on_hdr, SlowFn &&on_slow) {
        uint8_t type = mini[0] & 0xF0u;
        int n = std::min(5, static_cast<int>(mini[0] & 0x0Fu));
        if (type == 0x30u) {
            // GPS / D-PRS payload
            if (n > 0) {
                slow_frames_ok++;
                on_slow(0, mini + 1, n);
            }
        } else if (type == 0x40u) {
            // 20-byte text message (4 chunks x 5 bytes)
            int idx = mini[0] & 0x03u;
            std::memcpy(msg20 + idx * 5, mini + 1, 5);
            msg_mask |= static_cast<uint8_t>(1u << idx);
            if (msg_mask == 0x0Fu) {
                slow_frames_ok++;
                on_slow(1, msg20, 20);
                msg_mask = 0;
            }
        } else if (type == 0x50u) {
            // Slow-data repeated radio header
            if (n > 0) {
                for (int i = 0; i < n && rep_pos < 41; ++i) {
                    rep_hdr[rep_pos++] = mini[1 + i];
                }
                if (rep_pos >= 41) {
                    DprsHeaderInfo info{};
                    if (parse_dstar_header(rep_hdr, rssi, info)) {
                        headers_ok++;
                        on_hdr(info);
                    }
                    rep_pos = 0;
                }
            }
        } else if (type == 0x60u) {
            // Padding / squelch / empty
        }
    }

    template <typename HdrFn, typename SlowFn>
    void push_soft_bit(float raw_soft, float rssi, HdrFn &&on_hdr, SlowFn &&on_slow) {
        float soft = std::clamp(raw_soft * polarity, -1.0f, 1.0f);
        uint32_t bit = (soft > 0.0f) ? 1u : 0u;
        sync_sr = (sync_sr << 1) | bit;
        sync24_sr = ((sync24_sr << 1) | bit) & 0xFFFFFFu;
        bits_seen++;

        // 1. Active radio header collection
        if (collecting_hdr) {
            hdr_soft[static_cast<size_t>(hdr_pos++)] = soft;
            if (hdr_pos >= 660) {
                collecting_hdr = false;
                hdr_pos = 0;

                // Descramble using x^7 + x^4 + 1 initialized to 0x7F
                std::array<float, 660> descr{};
                uint8_t sr = 0x7Fu;
                for (int i = 0; i < 660; ++i) {
                    uint8_t fb = static_cast<uint8_t>(((sr >> 6) ^ (sr >> 3)) & 1u);
                    sr = static_cast<uint8_t>(((sr << 1) | fb) & 0x7Fu);
                    descr[static_cast<size_t>(i)] = fb ? -hdr_soft[static_cast<size_t>(i)] : hdr_soft[static_cast<size_t>(i)];
                }

                // De-interleave (24 rows: first 12 rows have 28 cols, last 12 rows have 27 cols)
                std::array<float, 660> coded{};
                for (int i = 0; i < 660; ++i) {
                    int r, c;
                    if (i < 336) {
                        r = i / 28;
                        c = i % 28;
                    } else {
                        int k = i - 336;
                        r = 12 + (k / 27);
                        c = k % 27;
                    }
                    coded[static_cast<size_t>(c * 24 + r)] = descr[static_cast<size_t>(i)];
                }

                uint8_t hdr_bytes[41]{};
                viterbi_decode_dstar_header(coded.data(), hdr_bytes);
                DprsHeaderInfo info{};
                if (parse_dstar_header(hdr_bytes, rssi, info)) {
                    headers_ok++;
                    on_hdr(info);
                    // Transition directly into DV 96-bit frame stream starting at sync frame 0
                    dv_locked = true;
                    dv_bit_pos = 0;
                    dv_frame_idx = 0;
                    sync_misses = 0;
                    have_first_slow = false;
                    msg_mask = 0;
                    rep_pos = 0;
                } else {
                    headers_crc_err++;
                }
            }
            return;
        }

        // 2. DV frame stream processing when locked
        if (dv_locked) {
            if (dv_bit_pos >= 72) {
                int sbit = dv_bit_pos - 72;
                int byte_idx = sbit / 8;
                int bit_in_b = sbit % 8;
                if (bit_in_b == 0) cur_slow[byte_idx] = 0;
                if (bit) cur_slow[byte_idx] |= static_cast<uint8_t>(1u << bit_in_b);
            }
            dv_bit_pos++;
            if (dv_bit_pos >= 96) {
                dv_bit_pos = 0;
                if (dv_frame_idx == 0) {
                    int err = popcount32((sync24_sr ^ DATA_SYNC_PAT_24) & 0xFFFFFFu);
                    if (err <= 3) {
                        sync_misses = 0;
                        have_first_slow = false;
                    } else {
                        sync_misses++;
                        if (sync_misses >= 3) {
                            dv_locked = false;
                            have_first_slow = false;
                        }
                    }
                } else {
                    // Descramble slow data bytes with {0x70, 0x4F, 0x93}
                    uint8_t d0 = cur_slow[0] ^ DSTAR_SCRAMBLE[0];
                    uint8_t d1 = cur_slow[1] ^ DSTAR_SCRAMBLE[1];
                    uint8_t d2 = cur_slow[2] ^ DSTAR_SCRAMBLE[2];
                    if (!have_first_slow) {
                        mini[0] = d0;
                        mini[1] = d1;
                        mini[2] = d2;
                        have_first_slow = true;
                    } else {
                        mini[3] = d0;
                        mini[4] = d1;
                        mini[5] = d2;
                        have_first_slow = false;
                        handle_mini_frame(rssi, std::forward<HdrFn>(on_hdr), std::forward<SlowFn>(on_slow));
                    }
                }
                dv_frame_idx = (dv_frame_idx + 1) % 21;
            }
            return;
        }

        // 3. Search for 15-bit radio header frame sync (preceded by alternating bit sync)
        if (bits_seen >= 24) {
            uint16_t tail15 = static_cast<uint16_t>(sync_sr & 0x7FFFu);
            int err15 = popcount32(static_cast<uint32_t>(tail15 ^ DSTAR_FRAME_SYNC));
            if (err15 == 0 || (err15 == 1 && count_alt_bits_before_sync15() >= 6)) {
                collecting_hdr = true;
                hdr_pos = 0;
                return;
            }
        }

        // 4. Mid-stream lock via 24-bit Data Sync (0x55 0x2D 0x16 LSB-first)
        if (bits_seen >= 24) {
            int err24 = popcount32((sync24_sr ^ DATA_SYNC_PAT_24) & 0xFFFFFFu);
            if (err24 <= 1) {
                dv_locked = true;
                dv_bit_pos = 0;
                dv_frame_idx = 1; // next 96-bit frame is slow data frame 1
                sync_misses = 0;
                have_first_slow = false;
                msg_mask = 0;
                rep_pos = 0;
            }
        }
    }
};

} // namespace

struct DprsDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    double if_hz = 250000.0;
    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf;
    FirFilter<Complex> ch_lpf;
    FirFilter<float> bb_lpf;
    int decim = 0;

    Complex prev_iq{1.0f, 0.0f};
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / SYMBOL_FS;
    float prev_fm = 0.0f, cur_fm = 0.0f;
    float dc_ema = 0.0f;
    float env_ema = 0.5f;
    float prev_s = 0.0f;
    double bit_phase = 0.0;

    DstarBranch pos_branch;
    DstarBranch neg_branch;

    float pwr_ema = 1e-6f;
    float rssi_dbfs = -90.0f;
    float snr_db = 0.0f;

    DprsHeaderCallback hdr_cb = nullptr;
    DprsSlowDataCallback slow_cb = nullptr;
    void *ud = nullptr;

    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    int spec_pos = 0;
    int spec_counter = 0;

    DprsDemodContext() {
        pos_branch.polarity = 1.0f;
        neg_branch.polarity = -1.0f;
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        configure(2048000.0, 250000.0);
    }

    ~DprsDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(double fs, double offset_hz) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        if_hz = offset_hz;
        stage1_lpf.design_lowpass(63, 18000.0, in_fs);
        ch_lpf.design_lowpass(47, 4500.0, INTERM_FS);
        bb_lpf.design_lowpass(25, 3200.0, SYMBOL_FS);
        resample_step = INTERM_FS / SYMBOL_FS;
        reset();
    }

    void reset() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        ch_lpf.reset();
        bb_lpf.reset();
        decim = 0;
        prev_iq = Complex(1.0f, 0.0f);
        resample_pos = 0.0;
        prev_fm = cur_fm = 0.0f;
        dc_ema = 0.0f;
        env_ema = 0.3f;
        prev_s = 0.0f;
        bit_phase = 0.0;
        pos_branch.reset();
        neg_branch.reset();
        spec_db.fill(-90.0f);
    }

    void update_spectrum() {
        for (int i = 0; i < SPEC_FFT; ++i) {
            int idx = (spec_pos + i) & (SPEC_FFT - 1);
            fft_re[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].real() * spec_win[static_cast<size_t>(i)];
            fft_im[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].imag() * spec_win[static_cast<size_t>(i)];
        }
        DSPSplitComplex sp{fft_re.data(), fft_im.data()};
        vDSP_fft_zip(spec_fft, &sp, 1, 8, FFT_FORWARD);
        constexpr int HALF = SPEC_FFT / 2;
        float noise_sum = 0.0f;
        float peak = -120.0f;
        for (int i = 0; i < SPEC_FFT; ++i) {
            int src = (i + HALF) & (SPEC_FFT - 1);
            float p = (fft_re[static_cast<size_t>(src)] * fft_re[static_cast<size_t>(src)] +
                       fft_im[static_cast<size_t>(src)] * fft_im[static_cast<size_t>(src)]) / (SPEC_FFT * SPEC_FFT);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.72f * spec_db[static_cast<size_t>(i)] + 0.28f * db;
            if (spec_db[static_cast<size_t>(i)] > peak) peak = spec_db[static_cast<size_t>(i)];
            if (i < 48 || i >= SPEC_FFT - 48) noise_sum += spec_db[static_cast<size_t>(i)];
        }
        snr_db = std::max(0.0f, peak - noise_sum / 96.0f);
    }

    void feed_audio(float raw_fm) {
        float x = bb_lpf.process(raw_fm);
        dc_ema = 0.999f * dc_ema + 0.001f * x;
        float s = x - dc_ema;
        env_ema = 0.995f * env_ema + 0.005f * std::max(std::abs(s), 0.02f);

        if ((s > 0.0f) != (prev_s > 0.0f)) {
            if (bit_phase < 0.5) {
                bit_phase *= 0.70;
            } else {
                bit_phase += (1.0 - bit_phase) * 0.30;
            }
        }
        prev_s = s;

        constexpr double STEP = BIT_RATE / SYMBOL_FS; // 0.1 per sample
        double prev_phase = bit_phase;
        bit_phase += STEP;
        if (prev_phase < 0.5 && bit_phase >= 0.5) {
            float soft = std::clamp(s / std::max(env_ema, 0.02f), -1.0f, 1.0f);
            auto emit_hdr = [&](const DprsHeaderInfo &info) {
                if (hdr_cb) hdr_cb(&info, ud);
            };
            auto emit_slow = [&](int kind, const uint8_t *bytes, int len) {
                if (slow_cb) slow_cb(kind, bytes, len, ud);
            };
            pos_branch.push_soft_bit(soft, rssi_dbfs, emit_hdr, emit_slow);
            neg_branch.push_soft_bit(soft, rssi_dbfs, emit_hdr, emit_slow);
        }
        if (bit_phase >= 1.0) {
            bit_phase -= 1.0;
        }
    }
};

extern "C" {

DprsDemodContext *dprs_demod_create(void) {
    return new DprsDemodContext();
}

void dprs_demod_destroy(DprsDemodContext *ctx) {
    delete ctx;
}

void dprs_demod_reset(DprsDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset();
    ctx->pos_branch.headers_ok = ctx->neg_branch.headers_ok = 0;
    ctx->pos_branch.headers_crc_err = ctx->neg_branch.headers_crc_err = 0;
    ctx->pos_branch.slow_frames_ok = ctx->neg_branch.slow_frames_ok = 0;
}

void dprs_demod_configure(DprsDemodContext *ctx, double sample_rate_hz, double if_freq_hz) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, if_freq_hz);
}

void dprs_demod_set_callbacks(
    DprsDemodContext *ctx,
    DprsHeaderCallback header_cb,
    DprsSlowDataCallback slow_cb,
    void *userdata
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->hdr_cb = header_cb;
    ctx->slow_cb = slow_cb;
    ctx->ud = userdata;
}

void dprs_demod_feed_iq_u8(DprsDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n_samples = byte_len / 2;
    const double dphi = -TWO_PI * ctx->if_hz / ctx->in_fs;

    for (size_t i = 0; i < n_samples; ++i) {
        float re = (static_cast<float>(iq[2 * i]) - 127.5f) * (1.0f / 127.5f);
        float im = (static_cast<float>(iq[2 * i + 1]) - 127.5f) * (1.0f / 127.5f);
        ctx->nco_phase += dphi;
        if (ctx->nco_phase < -M_PI) ctx->nco_phase += TWO_PI;
        if (ctx->nco_phase > M_PI) ctx->nco_phase -= TWO_PI;
        Complex mixed = Complex(re, im) * Complex(static_cast<float>(std::cos(ctx->nco_phase)), static_cast<float>(std::sin(ctx->nco_phase)));
        ctx->stage1_lpf.push(mixed);
        if (++ctx->decim < 8) continue;
        ctx->decim = 0;

        Complex d = ctx->stage1_lpf.compute();
        ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = d;
        ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
        if (++ctx->spec_counter >= 64) {
            ctx->spec_counter = 0;
            ctx->update_spectrum();
        }

        Complex f = ctx->ch_lpf.process(d);
        float pwr = std::norm(f);
        ctx->pwr_ema = 0.995f * ctx->pwr_ema + 0.005f * pwr;
        ctx->rssi_dbfs = 10.0f * std::log10(std::max(ctx->pwr_ema, 1e-10f));

        Complex prod = f * std::conj(ctx->prev_iq);
        ctx->prev_iq = f;
        float fm = std::atan2(prod.imag(), prod.real());

        ctx->prev_fm = ctx->cur_fm;
        ctx->cur_fm = fm;
        while (ctx->resample_pos < 1.0) {
            float mu = static_cast<float>(ctx->resample_pos);
            float s = ctx->prev_fm + (ctx->cur_fm - ctx->prev_fm) * mu;
            ctx->feed_audio(s);
            ctx->resample_pos += ctx->resample_step;
        }
        ctx->resample_pos -= 1.0;
    }
}

void dprs_demod_get_status(DprsDemodContext *ctx, DprsStatus *out) {
    if (!ctx || !out) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->voice_sync_locked = ctx->pos_branch.dv_locked || ctx->neg_branch.dv_locked;
    out->headers_ok = ctx->pos_branch.headers_ok + ctx->neg_branch.headers_ok;
    out->headers_crc_err = ctx->pos_branch.headers_crc_err + ctx->neg_branch.headers_crc_err;
    out->slow_frames_ok = ctx->pos_branch.slow_frames_ok + ctx->neg_branch.slow_frames_ok;
    out->signal_dbfs = ctx->rssi_dbfs;
    out->snr_db = ctx->snr_db;
}

void dprs_demod_get_spectrum(DprsDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (bins == SPEC_FFT) {
        std::memcpy(out_db, ctx->spec_db.data(), SPEC_FFT * sizeof(float));
        return;
    }
    for (int i = 0; i < bins; ++i) {
        int src = (i * SPEC_FFT) / bins;
        out_db[i] = ctx->spec_db[static_cast<size_t>(std::clamp(src, 0, SPEC_FFT - 1))];
    }
}

} // extern "C"
