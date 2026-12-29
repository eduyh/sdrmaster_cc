#include "include/rtty_psk_demod.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace {

using Complex = std::complex<float>;
constexpr double TWO_PI = 6.28318530717958647692;
constexpr double FS_IN = 48000.0;
constexpr double FS_AUD_SPEC = 12000.0; // 48000 / 4
constexpr double FS_DEC = 1500.0;       // 48000 / 32
constexpr int SPEC_FFT = 1024;          // 12000 / 1024 = 11.72 Hz/bin

// ITA2 Baudot LTRS & FIGS tables (indices 0..31)
constexpr char ITA2_LTRS[32] = {
    0, 'E', '\n', 'A', ' ', 'S', 'I', 'U',
    '\r', 'D', 'R', 'J', 'N', 'F', 'C', 'K',
    'T', 'Z', 'L', 'W', 'H', 'Y', 'P', 'Q',
    'O', 'B', 'G', 0, 'M', 'X', 'V', 0
};

constexpr char ITA2_FIGS[32] = {
    0, '3', '\n', '-', ' ', '\'', '8', '7',
    '\r', '$', '4', '\a', ',', '!', ':', '(',
    '5', '"', ')', '2', '#', '6', '0', '1',
    '9', '?', '&', 0, '.', '/', ';', 0
};

// Complete standard PSK31 Varicode table (ASCII 0..127)
static const char *const PSK31_VARICODE[128] = {
    "1010101011", "1011011011", "1011101101", "1101110111", "1011101011", "1101011111", "1011101111", "1011111101",
    "1011111111", "11101111",   "11101",      "1101101111", "1011011101", "11111",      "1101110101", "1110101011",
    "1011110111", "1011110101", "1110101101", "1110101111", "1101011011", "1101101011", "1101101101", "1101010111",
    "1101111011", "1101111101", "1110110111", "1101010101", "1101011101", "1110111011", "1011111011", "1101111111",
    "1",          "111111111",  "101011111",  "111110101",  "111011011",  "1011010101", "1010111011", "101111111",
    "11111011",   "11110111",   "101101111",  "111011111",  "1110101",    "110101",     "1010111",    "110101111",
    "10110111",   "10111101",   "11101101",   "11111111",   "101110111",  "101011011",  "101101011",  "110101101",
    "110101011",  "110110111",  "11110101",   "110111101",  "111101101",  "1010101",    "111010111",  "1010101111",
    "1010111101", "1111101",    "11101011",   "10101101",   "10110101",   "1110111",    "11011011",   "11111101",
    "101010101",  "1111111",    "111111101",  "101111101",  "11010111",   "10111011",   "11011101",   "10101011",
    "11010101",   "111011101",  "10101111",   "1101111",    "1101101",    "101010111",  "110110101",  "101011101",
    "101110101",  "101111011",  "1010101101", "111110111",  "111101111",  "111111011",  "1010111111", "101101101",
    "1011011111", "1011",       "1011111",    "101111",     "101101",     "11",         "111101",     "1011011",
    "101011",     "1101",       "111101011",  "10111111",   "11011",      "111011",     "1111",       "111",
    "111111",     "110111111",  "10101",      "10111",      "101",        "110111",     "1111011",    "1101011",
    "11011111",   "1011101",    "111010101",  "1010110111", "110111011",  "1010110101", "1011010111", "1110110101"
};

int decode_varicode(const std::string &bits) {
    if (bits.empty()) return -1;
    for (int ch = 0; ch < 128; ++ch) {
        if (bits == PSK31_VARICODE[ch]) return ch;
    }
    return -1;
}

template <typename T>
class FirFilter {
public:
    void design_lowpass(int taps, double cutoff_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(taps_, 0.0f);
        hist_.assign(taps_, T{});
        pos_ = 0;
        double fc = std::clamp(cutoff_hz / fs, 0.001, 0.48);
        int mid = (taps_ - 1) / 2;
        double sum = 0.0;
        for (int i = 0; i < taps_; ++i) {
            double n = static_cast<double>(i - mid);
            double sinc = (n == 0.0) ? (2.0 * fc) : (std::sin(TWO_PI * fc * n) / (M_PI * n));
            double w = 0.42 - 0.5 * std::cos(TWO_PI * i / (taps_ - 1))
                            + 0.08 * std::cos(4.0 * M_PI * i / (taps_ - 1));
            coeffs_[i] = static_cast<float>(sinc * w);
            sum += coeffs_[i];
        }
        if (sum > 0.0) {
            for (float &c : coeffs_) c = static_cast<float>(c / sum);
        }
    }

    void reset() {
        std::fill(hist_.begin(), hist_.end(), T{});
        pos_ = 0;
    }

    inline void push(const T &x) {
        hist_[pos_] = x;
        if (++pos_ >= taps_) pos_ = 0;
    }

    inline T compute() const {
        T acc{};
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[idx] * coeffs_[k];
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

} // namespace

struct RttyPskDemodContext {
    std::mutex mutex;
    RttyPskCharCallback cb = nullptr;
    void *ud = nullptr;

    int mode = RTTY_PSK_MODE_RTTY;
    float center_hz = 1500.0f;
    float rtty_baud = 45.45f;
    float rtty_shift_hz = 170.0f;
    bool rtty_invert = false;
    bool rtty_usos = true;
    bool psk_afc = true;

    // RTTY state
    double mark_nco = 0.0;
    double space_nco = 0.0;
    FirFilter<Complex> mark_lpf;
    FirFilter<Complex> space_lpf;
    int rtty_decim = 0;
    bool rtty_in_char = false;
    bool rtty_prev_mark = true;
    double rtty_pos = 0.0;
    int rtty_bit_idx = 0;
    uint8_t rtty_byte = 0;
    bool rtty_figs = false;
    float rtty_metric_ema = 0.0f;

    // BPSK31 state
    double psk_nco = 0.0;
    double psk_freq_hz = 1500.0;
    FirFilter<Complex> psk_pre_lpf;
    FirFilter<Complex> psk_matched; // 48-sample matched filter at 1500 Hz
    int psk_decim = 0;
    std::array<Complex, 48> psk_ring{};
    int psk_sym_cnt = 0;
    double psk_sym_pos = 0.0;
    Complex psk_prev_sym{1.0f, 0.0f};
    std::string psk_bits;
    int psk_zero_run = 0;
    float psk_env_ema = 0.0f;
    float psk_noise_ema = 0.01f;

    // Audio spectrum (12 kHz decimated)
    FirFilter<float> spec_lpf;
    int spec_decim = 0;
    FFTSetup spec_fft = nullptr;
    std::array<float, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    int spec_pos = 0;
    int spec_acc = 0;

    float snr_db = 0.0f;
    float signal_level = 0.0f;
    bool carrier_detected = false;
    uint64_t chars_decoded = 0;

    RttyPskDemodContext() {
        spec_fft = vDSP_create_fftsetup(10, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        spec_lpf.design_lowpass(31, 3200.0, FS_IN);
        reconfigure_filters();
    }

    ~RttyPskDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void reconfigure_filters() {
        double bw = std::max(28.0, static_cast<double>(rtty_baud) * 0.85);
        mark_lpf.design_lowpass(63, bw * 1.4, FS_IN);
        space_lpf.design_lowpass(63, bw * 1.4, FS_IN);
        psk_pre_lpf.design_lowpass(63, 250.0, FS_IN);
        psk_matched.design_lowpass(47, 32.0, FS_DEC);
        psk_freq_hz = center_hz;
    }

    void reset_state() {
        mark_nco = 0.0;
        space_nco = 0.0;
        mark_lpf.reset();
        space_lpf.reset();
        rtty_decim = 0;
        rtty_in_char = false;
        rtty_prev_mark = true;
        rtty_pos = 0.0;
        rtty_bit_idx = 0;
        rtty_byte = 0;
        rtty_figs = false;

        psk_nco = 0.0;
        psk_freq_hz = center_hz;
        psk_pre_lpf.reset();
        psk_matched.reset();
        psk_decim = 0;
        psk_sym_pos = 0.0;
        psk_prev_sym = Complex(1.0f, 0.0f);
        psk_bits.clear();
        psk_zero_run = 0;
        psk_env_ema = 0.0f;
        psk_noise_ema = 0.01f;
        carrier_detected = false;
    }

    void emit_char(char ch) {
        if (ch == 0 || !cb) return;
        char buf[2] = {ch, '\0'};
        chars_decoded++;
        cb(buf, ud);
    }

    void update_spectrum() {
        std::array<float, SPEC_FFT> re{}, im{};
        for (int i = 0; i < SPEC_FFT; ++i) {
            int idx = (spec_pos + i) & (SPEC_FFT - 1);
            re[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)] * spec_win[static_cast<size_t>(i)];
        }
        DSPSplitComplex sp{re.data(), im.data()};
        vDSP_fft_zip(spec_fft, &sp, 1, 10, FFT_FORWARD);
        float peak = -120.0f;
        float noise = 0.0f;
        int ncnt = 0;
        for (int i = 0; i < SPEC_FFT / 2; ++i) {
            float p = (re[static_cast<size_t>(i)] * re[static_cast<size_t>(i)] +
                       im[static_cast<size_t>(i)] * im[static_cast<size_t>(i)]) / (SPEC_FFT * SPEC_FFT * 0.125f);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.65f * spec_db[static_cast<size_t>(i)] + 0.35f * db;
            float hz = static_cast<float>(i) * static_cast<float>(FS_AUD_SPEC / SPEC_FFT);
            if (hz >= 200.0f && hz <= 2800.0f) {
                if (spec_db[static_cast<size_t>(i)] > peak) peak = spec_db[static_cast<size_t>(i)];
                noise += spec_db[static_cast<size_t>(i)];
                ncnt++;
            }
        }
        if (ncnt > 0) snr_db = std::max(0.0f, peak - noise / static_cast<float>(ncnt));
    }

    void process_rtty_sample(float x) {
        double f_mark = rtty_invert ? (center_hz - rtty_shift_hz) : center_hz;
        double f_space = rtty_invert ? center_hz : (center_hz - rtty_shift_hz);

        mark_nco += TWO_PI * (-f_mark) / FS_IN;
        if (mark_nco > M_PI) mark_nco -= TWO_PI;
        else if (mark_nco < -M_PI) mark_nco += TWO_PI;
        space_nco += TWO_PI * (-f_space) / FS_IN;
        if (space_nco > M_PI) space_nco -= TWO_PI;
        else if (space_nco < -M_PI) space_nco += TWO_PI;

        Complex mm(x * static_cast<float>(std::cos(mark_nco)), x * static_cast<float>(std::sin(mark_nco)));
        Complex sm(x * static_cast<float>(std::cos(space_nco)), x * static_cast<float>(std::sin(space_nco)));
        mark_lpf.push(mm);
        space_lpf.push(sm);

        if (++rtty_decim < 32) return;
        rtty_decim = 0;

        float mag_m = std::abs(mark_lpf.compute());
        float mag_s = std::abs(space_lpf.compute());
        float metric = mag_m - mag_s;
        rtty_metric_ema = 0.85f * rtty_metric_ema + 0.15f * metric;
        bool is_mark = rtty_metric_ema >= 0.0f;
        float tot = mag_m + mag_s;
        carrier_detected = tot > 0.015f;

        const double spb = FS_DEC / static_cast<double>(std::max(10.0f, rtty_baud));

        if (!rtty_in_char) {
            if (rtty_prev_mark && !is_mark && carrier_detected) {
                // Start bit edge (Mark -> Space)
                rtty_in_char = true;
                rtty_pos = 0.5;
                rtty_bit_idx = -1; // verify start bit at 0.5 * spb first
                rtty_byte = 0;
            }
            rtty_prev_mark = is_mark;
            return;
        }

        rtty_prev_mark = is_mark;
        rtty_pos += 1.0;

        double target = (rtty_bit_idx < 0) ? (0.5 * spb) : ((1.5 + rtty_bit_idx) * spb);
        if (rtty_pos >= target) {
            if (rtty_bit_idx < 0) {
                if (is_mark) {
                    // False start
                    rtty_in_char = false;
                } else {
                    rtty_bit_idx = 0;
                }
            } else if (rtty_bit_idx < 5) {
                if (is_mark) rtty_byte |= static_cast<uint8_t>(1u << rtty_bit_idx);
                rtty_bit_idx++;
            } else {
                // Stop bit (should be Mark)
                rtty_in_char = false;
                if (is_mark) {
                    uint8_t code = rtty_byte & 0x1Fu;
                    if (code == 0x1Fu) rtty_figs = false;
                    else if (code == 0x1Bu) rtty_figs = true;
                    else if (code == 0x04u) {
                        if (rtty_usos) rtty_figs = false;
                        emit_char(' ');
                    } else {
                        char ch = rtty_figs ? ITA2_FIGS[code] : ITA2_LTRS[code];
                        if (ch != 0) emit_char(ch);
                    }
                }
            }
        }
    }

    void process_psk_sample(float x) {
        psk_nco += TWO_PI * (-psk_freq_hz) / FS_IN;
        if (psk_nco > M_PI) psk_nco -= TWO_PI;
        else if (psk_nco < -M_PI) psk_nco += TWO_PI;
        Complex mixed(x * static_cast<float>(std::cos(psk_nco)), x * static_cast<float>(std::sin(psk_nco)));
        psk_pre_lpf.push(mixed);

        if (++psk_decim < 32) return;
        psk_decim = 0;

        Complex z = psk_matched.process(psk_pre_lpf.compute());
        float mag = std::abs(z);
        psk_env_ema = 0.96f * psk_env_ema + 0.04f * mag;
        if (mag < psk_env_ema * 0.5f) {
            psk_noise_ema = 0.99f * psk_noise_ema + 0.01f * mag;
        }
        carrier_detected = (psk_env_ema > 0.008f) && (psk_env_ema > psk_noise_ema * 1.4f);

        // 48 samples / bit at 1500 Hz for 31.25 baud
        constexpr double SPB = FS_DEC / 31.25; // 48.0
        double prev_pos = psk_sym_pos;
        psk_sym_pos += 1.0 / SPB;

        if (prev_pos < 0.5 && psk_sym_pos >= 0.5) {
            Complex sym = z;
            Complex diff = sym * std::conj(psk_prev_sym);
            psk_prev_sym = sym;

            int bit = (diff.real() >= 0.0f) ? 1 : 0; // phase flip = 0, same phase = 1

            // Slow AFC based on residual phase error when unlocked to carrier center
            if (psk_afc && carrier_detected) {
                float phase_err = std::atan2(diff.imag(), std::fabs(diff.real()));
                double df = phase_err * 31.25 / TWO_PI;
                psk_freq_hz = std::clamp(psk_freq_hz + df * 0.08,
                                         static_cast<double>(center_hz) - 35.0,
                                         static_cast<double>(center_hz) + 35.0);
            }

            if (bit == 0) {
                psk_zero_run++;
                if (psk_zero_run >= 2) {
                    // End of Varicode character: strip trailing '0'
                    if (!psk_bits.empty() && psk_bits.back() == '0') psk_bits.pop_back();
                    if (!psk_bits.empty()) {
                        int ch = decode_varicode(psk_bits);
                        if (ch >= 0 && (ch == '\r' || ch == '\n' || ch == '\t' || (ch >= 0x20 && ch <= 0x7E))) {
                            emit_char(static_cast<char>(ch));
                        }
                        psk_bits.clear();
                    }
                } else {
                    psk_bits.push_back('0');
                }
            } else {
                psk_zero_run = 0;
                psk_bits.push_back('1');
            }
            if (psk_bits.size() > 14) psk_bits.clear();
        }
        if (psk_sym_pos >= 1.0) psk_sym_pos -= 1.0;
    }
};

extern "C" {

RttyPskDemodContext *rtty_psk_demod_create(void) {
    return new RttyPskDemodContext();
}

void rtty_psk_demod_destroy(RttyPskDemodContext *ctx) {
    delete ctx;
}

void rtty_psk_demod_reset(RttyPskDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
}

void rtty_psk_demod_configure(
    RttyPskDemodContext *ctx,
    int mode,
    float center_hz,
    float rtty_baud,
    float rtty_shift_hz,
    bool rtty_invert,
    bool rtty_usos,
    bool psk_afc
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->mode = mode;
    ctx->center_hz = std::clamp(center_hz, 300.0f, 3000.0f);
    ctx->rtty_baud = std::clamp(rtty_baud, 20.0f, 200.0f);
    ctx->rtty_shift_hz = std::clamp(rtty_shift_hz, 50.0f, 1200.0f);
    ctx->rtty_invert = rtty_invert;
    ctx->rtty_usos = rtty_usos;
    ctx->psk_afc = psk_afc;
    ctx->reconfigure_filters();
    ctx->reset_state();
}

void rtty_psk_demod_set_callback(RttyPskDemodContext *ctx, RttyPskCharCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void rtty_psk_demod_feed_audio_48k(RttyPskDemodContext *ctx, const float *mono, int count) {
    if (!ctx || !mono || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);

    float max_abs = 0.0f;
    for (int i = 0; i < count; ++i) {
        float x = mono[i];
        float ax = std::fabs(x);
        if (ax > max_abs) max_abs = ax;

        if (ctx->mode == RTTY_PSK_MODE_BPSK31) {
            ctx->process_psk_sample(x);
        } else {
            ctx->process_rtty_sample(x);
        }

        ctx->spec_lpf.push(x);
        if (++ctx->spec_decim >= 4) {
            ctx->spec_decim = 0;
            ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = ctx->spec_lpf.compute();
            ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
            if (++ctx->spec_acc >= 1200) {
                ctx->spec_acc = 0;
                ctx->update_spectrum();
            }
        }
    }
    ctx->signal_level = 0.7f * ctx->signal_level + 0.3f * max_abs;
}

void rtty_psk_demod_get_status(RttyPskDemodContext *ctx, RttyPskStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->mode = ctx->mode;
    out->carrier_hz = (ctx->mode == RTTY_PSK_MODE_BPSK31) ? static_cast<float>(ctx->psk_freq_hz) : ctx->center_hz;
    out->snr_db = ctx->snr_db;
    out->carrier_detected = ctx->carrier_detected;
    out->chars_decoded = ctx->chars_decoded;
    out->signal_level = ctx->signal_level;
}

void rtty_psk_demod_get_audio_spectrum(RttyPskDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    // Display 200..2800 Hz
    constexpr double BIN_HZ = FS_AUD_SPEC / SPEC_FFT;
    for (int i = 0; i < bins; ++i) {
        double hz = 200.0 + 2600.0 * (static_cast<double>(i) / std::max(1, bins - 1));
        int idx = std::clamp(static_cast<int>(std::lround(hz / BIN_HZ)), 0, SPEC_FFT / 2 - 1);
        out_db[i] = ctx->spec_db[static_cast<size_t>(idx)];
    }
}

} // extern "C"
