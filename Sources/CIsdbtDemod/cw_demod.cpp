#include "include/cw_demod.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

using Complex = std::complex<float>;
constexpr double TWO_PI = 6.28318530717958647692;
constexpr double FS_12K = 12000.0;
constexpr int SPEC_FFT = 1024;
constexpr int SPEC_BINS = 128; // 200..2600 Hz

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

static const std::unordered_map<std::string, const char *> &intl_morse_table() {
    static const std::unordered_map<std::string, const char *> t = {
        {".-", "A"}, {"-...", "B"}, {"-.-.", "C"}, {"-..", "D"}, {".", "E"},
        {"..-.", "F"}, {"--.", "G"}, {"....", "H"}, {"..", "I"}, {".---", "J"},
        {"-.-", "K"}, {".-..", "L"}, {"--", "M"}, {"-.", "N"}, {"---", "O"},
        {".--.", "P"}, {"--.-", "Q"}, {".-.", "R"}, {"...", "S"}, {"-", "T"},
        {"..-", "U"}, {"...-", "V"}, {".--", "W"}, {"-..-", "X"}, {"-.--", "Y"},
        {"--..", "Z"},
        {"-----", "0"}, {".----", "1"}, {"..---", "2"}, {"...--", "3"}, {"....-", "4"},
        {".....", "5"}, {"-....", "6"}, {"--...", "7"}, {"---..", "8"}, {"----.", "9"},
        {".-.-.-", "."}, {"--..--", ","}, {"..--..", "?"}, {"-..-.", "/"}, {"-....-", "-"},
        {"-.--.", "("}, {"-.--.-", ")"}, {".--.-.", "@"}, {"---...", ":"}, {"-.-.-.", ";"},
        {".-...", "&"}, {".-..-.", "\""}, {".----.", "'"}, {"-.-.--", "!"}, {"..--.-", "_"},
        {"...-..-", "$"}, {"-...-", "="}, {".-.-.", "+"},
        // Common prosigns
        {"...-.-", "<SK>"}, {"-.--.", "("},
    };
    return t;
}

// Exact Wabun Morse table (カタカナ + 濁点 + 半濁点 + 長音 + 数字 + 句読点)
static const std::unordered_map<std::string, const char *> &wabun_table_exact() {
    static const std::unordered_map<std::string, const char *> t = {
        {"--.--", "ア"}, {".-", "イ"}, {"..-", "ウ"}, {"-.---", "エ"}, {".-...", "オ"},
        {".-..", "カ"}, {"-.-..", "キ"}, {"...-", "ク"}, {"-.--", "ケ"}, {"----", "コ"},
        {"-.-.-", "サ"}, {"--.-.", "シ"}, {"---.", "ス"}, {".---.", "セ"}, {"---..", "ソ"},
        {"-.", "タ"}, {"..-.", "チ"}, {".--.", "ツ"}, {".-.--", "テ"}, {"..-..", "ト"},
        {".-.", "ナ"}, {"-.-.", "ニ"}, {"....", "ヌ"}, {"--.-", "ネ"}, {"..--", "ノ"},
        {"-...", "ハ"}, {"--..-", "ヒ"}, {"--..", "フ"}, {".", "ヘ"}, {"-..", "ホ"},
        {"-..-", "マ"}, {"..-.-", "ミ"}, {"-", "ム"}, {"-...-", "メ"}, {"-..-.", "モ"},
        {".--", "ヤ"}, {"-..--", "ユ"}, {"--", "ヨ"},
        {"...", "ラ"}, {"--.", "リ"}, {"-.--.", "ル"}, {"---", "レ"}, {".-.-", "ロ"},
        {"-.-", "ワ"}, {".-..-", "ヰ"}, {".--..", "ヱ"}, {".---", "ヲ"}, {".-.-.", "ン"},
        {"..", "゛"}, {"..--.", "゜"}, {".--.-", "ー"},
        {"-----", "0"}, {".----", "1"}, {"..---", "2"}, {"...--", "3"}, {"....-", "4"},
        {".....", "5"}, {"-....", "6"}, {"--...", "7"}, {"---..", "8"}, {"----.", "9"},
        {".-.-..", "、"}, {".-.-.-", "。"},
    };
    return t;
}

} // namespace

struct CwDemodContext {
    std::mutex mutex;
    float target_tone_hz = 700.0f;
    float tracked_tone_hz = 700.0f;
    float bandwidth_hz = 150.0f;
    bool auto_track = true;
    bool wabun_mode = false;
    bool in_wabun_shift = false;
    float fixed_wpm = 0.0f;

    CwCharCallback cb = nullptr;
    void *ud = nullptr;

    // 48 kHz -> 12 kHz decimator
    FirFilter<float> decim_lpf;
    int decim4 = 0;

    // 12 kHz -> complex mix -> cascaded 2-stage LPF -> 1000 Hz envelope ticks
    double nco_phase = 0.0;
    FirFilter<Complex> bb_lpf1;
    FirFilter<Complex> bb_lpf2;
    int env_decim = 0;
    float env_accum = 0.0f;

    // Adaptive envelope & keying state (1 ms ticks)
    float peak_env = 0.02f;
    float noise_env = 0.005f;
    float last_env = 0.0f;
    float snr_db = 0.0f;
    bool key_down = false;
    int raw_state_ms = 0;
    bool raw_state = false;
    int mark_ms = 0;
    int space_ms = 0;

    // Adaptive WPM timing
    float dot_ms = 60.0f; // 20 WPM default
    std::string symbol_buf;
    std::string prev_char_for_shift;
    bool word_space_emitted = true;
    uint64_t chars_decoded = 0;

    // 1024-pt FFT spectrum @ 12 kHz (11.71875 Hz / bin)
    FFTSetup spec_fft = nullptr;
    std::array<float, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    std::array<float, SPEC_BINS> spec_db{};
    int spec_pos = 0;
    int spec_counter = 0;

    CwDemodContext() {
        spec_fft = vDSP_create_fftsetup(10, kFFTRadix2); // 2^10 = 1024
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        decim_lpf.design_lowpass(33, 3000.0, 48000.0);
        design_tone_filters();
    }

    ~CwDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void design_tone_filters() {
        float half_bw = std::clamp(bandwidth_hz * 0.5f, 30.0f, 400.0f);
        bb_lpf1.design_lowpass(63, std::max(half_bw * 1.4f, 60.0f), FS_12K);
        bb_lpf2.design_lowpass(63, half_bw, FS_12K);
    }

    void reset() {
        decim_lpf.reset();
        bb_lpf1.reset();
        bb_lpf2.reset();
        decim4 = 0;
        nco_phase = 0.0;
        env_decim = 0;
        env_accum = 0.0f;
        peak_env = 0.02f;
        noise_env = 0.005f;
        last_env = 0.0f;
        snr_db = 0.0f;
        key_down = false;
        raw_state = false;
        raw_state_ms = 0;
        mark_ms = 0;
        space_ms = 0;
        dot_ms = (fixed_wpm >= 5.0f && fixed_wpm <= 45.0f) ? (1200.0f / fixed_wpm) : 60.0f;
        symbol_buf.clear();
        prev_char_for_shift.clear();
        word_space_emitted = true;
        in_wabun_shift = wabun_mode;
        tracked_tone_hz = target_tone_hz;
        spec_ring.fill(0.0f);
        spec_db.fill(-90.0f);
        spec_pos = 0;
        spec_counter = 0;
    }

    void emit_utf8(const char *s) {
        if (!s || !s[0]) return;
        chars_decoded++;
        if (cb) cb(s, ud);
    }

    void flush_symbol() {
        if (symbol_buf.empty()) return;
        std::string code = symbol_buf;
        symbol_buf.clear();

        // Check Wabun shift triggers (ホレ = -.. --- = -..---? Actually ホレ is 2 chars "-.." then "---")
        // Also support standard prosign / Latin switch
        if (code == "...-.-") {
            in_wabun_shift = false;
            if (!wabun_mode) emit_utf8("<SK>");
            prev_char_for_shift.clear();
            return;
        }
        if (code == "-..---") {
            in_wabun_shift = true;
            prev_char_for_shift.clear();
            return;
        }

        const bool use_wabun = wabun_mode || in_wabun_shift;
        if (use_wabun) {
            auto &tbl = wabun_table_exact();
            auto it = tbl.find(code);
            if (it != tbl.end()) {
                std::string ch = it->second;
                if (ch == "タ" && prev_char_for_shift == "ラ") {
                    // ラタ => exit Wabun shift
                    in_wabun_shift = false;
                }
                prev_char_for_shift = ch;
                emit_utf8(ch.c_str());
                word_space_emitted = false;
                return;
            }
        }

        auto &itbl = intl_morse_table();
        auto it = itbl.find(code);
        if (it != itbl.end()) {
            std::string ch = it->second;
            if (!use_wabun && ch == "E" && prev_char_for_shift == "H") {
                // Keep plain
            }
            if (ch == "レ" || ch == "O") {
                if (prev_char_for_shift == "D" && wabun_mode) {
                    in_wabun_shift = true;
                }
            }
            prev_char_for_shift = ch;
            emit_utf8(ch.c_str());
            word_space_emitted = false;
        } else {
            emit_utf8("?");
            word_space_emitted = false;
        }
    }

    void step_1ms(float env) {
        last_env = env;
        if (env > peak_env) {
            peak_env = 0.72f * peak_env + 0.28f * env;
        } else {
            peak_env = 0.9992f * peak_env + 0.0008f * env;
        }
        if (env < noise_env) {
            noise_env = 0.92f * noise_env + 0.08f * env;
        } else if (!key_down) {
            noise_env = 0.996f * noise_env + 0.004f * env;
        }
        noise_env = std::max(noise_env, 1e-4f);
        peak_env = std::max(peak_env, noise_env * 1.1f);

        float snr_lin = peak_env / noise_env;
        snr_db = 20.0f * std::log10(std::max(snr_lin, 1.0f));

        float span = peak_env - noise_env;
        float on_thr = noise_env + 0.45f * span;
        float off_thr = noise_env + 0.30f * span;
        bool valid_snr = (peak_env > noise_env * 2.0f) && (peak_env > 0.005f);

        bool desired = raw_state;
        if (!valid_snr) {
            desired = false;
        } else if (!key_down) {
            if (env > on_thr) desired = true;
            else desired = false;
        } else {
            if (env < off_thr) desired = false;
            else desired = true;
        }

        if (desired != raw_state) {
            raw_state = desired;
            raw_state_ms = 1;
        } else {
            raw_state_ms++;
        }

        // 15 ms glitch debounce
        if (raw_state != key_down && raw_state_ms >= 15) {
            if (raw_state) {
                // Rising edge: finalize prior space
                key_down = true;
                mark_ms = raw_state_ms;
                space_ms = 0;
            } else {
                // Falling edge: finalize prior mark
                key_down = false;
                int dur = mark_ms;
                mark_ms = 0;
                space_ms = raw_state_ms;
                if (dur >= 18) {
                    if (dur < static_cast<int>(dot_ms * 2.0f)) {
                        symbol_buf.push_back('.');
                        if (fixed_wpm <= 0.0f) {
                            dot_ms = std::clamp(0.80f * dot_ms + 0.20f * static_cast<float>(dur), 26.6f, 240.0f);
                        }
                    } else {
                        symbol_buf.push_back('-');
                        if (fixed_wpm <= 0.0f) {
                            float est_dot = static_cast<float>(dur) / 3.0f;
                            dot_ms = std::clamp(0.82f * dot_ms + 0.18f * est_dot, 26.6f, 240.0f);
                        }
                    }
                    word_space_emitted = false;
                }
            }
            return;
        }

        if (key_down) {
            mark_ms++;
        } else {
            space_ms++;
            if (!symbol_buf.empty() && space_ms >= static_cast<int>(dot_ms * 2.2f)) {
                flush_symbol();
            }
            if (!word_space_emitted && space_ms >= static_cast<int>(dot_ms * 5.5f)) {
                emit_utf8(" ");
                word_space_emitted = true;
            }
        }
    }

    void update_spectrum() {
        for (int i = 0; i < SPEC_FFT; ++i) {
            int idx = (spec_pos + i) & (SPEC_FFT - 1);
            fft_re[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)] * spec_win[static_cast<size_t>(i)];
            fft_im[static_cast<size_t>(i)] = 0.0f;
        }
        DSPSplitComplex sp{fft_re.data(), fft_im.data()};
        vDSP_fft_zip(spec_fft, &sp, 1, 10, FFT_FORWARD);

        constexpr double BIN_HZ = FS_12K / SPEC_FFT; // 11.71875 Hz
        constexpr float F_MIN = 200.0f;
        constexpr float F_MAX = 2600.0f;

        for (int i = 0; i < SPEC_BINS; ++i) {
            float f = F_MIN + (F_MAX - F_MIN) * (static_cast<float>(i) / static_cast<float>(SPEC_BINS - 1));
            int b = std::clamp(static_cast<int>(std::lround(f / BIN_HZ)), 0, SPEC_FFT / 2 - 1);
            float p = (fft_re[static_cast<size_t>(b)] * fft_re[static_cast<size_t>(b)] +
                       fft_im[static_cast<size_t>(b)] * fft_im[static_cast<size_t>(b)]) / (SPEC_FFT * SPEC_FFT * 0.25f);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.65f * spec_db[static_cast<size_t>(i)] + 0.35f * db;
        }

        if (auto_track) {
            int b_lo = std::max(1, static_cast<int>((target_tone_hz - 150.0f) / BIN_HZ));
            int b_hi = std::min(SPEC_FFT / 2 - 2, static_cast<int>((target_tone_hz + 150.0f) / BIN_HZ));
            float best_p = 0.0f;
            float sum_p = 0.0f;
            int cnt = 0;
            int best_b = -1;
            for (int b = b_lo; b <= b_hi; ++b) {
                float p = fft_re[static_cast<size_t>(b)] * fft_re[static_cast<size_t>(b)] +
                          fft_im[static_cast<size_t>(b)] * fft_im[static_cast<size_t>(b)];
                sum_p += p;
                cnt++;
                if (p > best_p) {
                    best_p = p;
                    best_b = b;
                }
            }
            float avg_p = cnt > 0 ? sum_p / static_cast<float>(cnt) : 0.0f;
            if (best_b > 0 && best_p > avg_p * 6.0f) {
                float peak_hz = static_cast<float>(best_b * BIN_HZ);
                tracked_tone_hz = 0.85f * tracked_tone_hz + 0.15f * peak_hz;
            }
        } else {
            tracked_tone_hz = target_tone_hz;
        }
    }
};

extern "C" {

CwDemodContext *cw_demod_create(void) {
    return new CwDemodContext();
}

void cw_demod_destroy(CwDemodContext *ctx) {
    delete ctx;
}

void cw_demod_reset(CwDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->chars_decoded = 0;
    ctx->reset();
}

void cw_demod_configure(
    CwDemodContext *ctx,
    float tone_hz,
    float bandwidth_hz,
    bool auto_track_tone,
    bool japanese_wabun,
    float fixed_wpm
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->target_tone_hz = std::clamp(tone_hz, 250.0f, 2400.0f);
    if (!auto_track_tone || std::abs(ctx->tracked_tone_hz - ctx->target_tone_hz) > 150.0f) {
        ctx->tracked_tone_hz = ctx->target_tone_hz;
    }
    ctx->bandwidth_hz = std::clamp(bandwidth_hz, 60.0f, 400.0f);
    ctx->auto_track = auto_track_tone;
    ctx->wabun_mode = japanese_wabun;
    if (japanese_wabun) ctx->in_wabun_shift = true;
    ctx->fixed_wpm = fixed_wpm;
    if (fixed_wpm >= 5.0f && fixed_wpm <= 45.0f) {
        ctx->dot_ms = 1200.0f / fixed_wpm;
    }
    ctx->design_tone_filters();
}

void cw_demod_set_char_callback(CwDemodContext *ctx, CwCharCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void cw_demod_feed_audio_48k(CwDemodContext *ctx, const float *mono, int count) {
    if (!ctx || !mono || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);

    for (int i = 0; i < count; ++i) {
        ctx->decim_lpf.push(mono[i]);
        if (++ctx->decim4 < 4) continue;
        ctx->decim4 = 0;
        float x = ctx->decim_lpf.compute();

        ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = x;
        ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
        if (++ctx->spec_counter >= 512) {
            ctx->spec_counter = 0;
            ctx->update_spectrum();
        }

        ctx->nco_phase -= TWO_PI * ctx->tracked_tone_hz / FS_12K;
        if (ctx->nco_phase < -M_PI) ctx->nco_phase += TWO_PI;
        Complex mixed = Complex(x * static_cast<float>(std::cos(ctx->nco_phase)),
                                x * static_cast<float>(std::sin(ctx->nco_phase)));
        Complex c1 = ctx->bb_lpf1.process(mixed);
        Complex c2 = ctx->bb_lpf2.process(c1);
        ctx->env_accum += std::abs(c2);
        if (++ctx->env_decim >= 12) {
            ctx->env_decim = 0;
            float env = ctx->env_accum * (1.0f / 12.0f);
            ctx->env_accum = 0.0f;
            ctx->step_1ms(env);
        }
    }
}

void cw_demod_get_status(CwDemodContext *ctx, CwStatus *out) {
    if (!ctx || !out) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->wpm = std::clamp(1200.0f / std::max(ctx->dot_ms, 20.0f), 5.0f, 45.0f);
    out->tone_hz = ctx->tracked_tone_hz;
    out->snr_db = ctx->snr_db;
    out->key_down = ctx->key_down;
    out->chars_decoded = ctx->chars_decoded;
    out->signal_level = ctx->last_env;
}

void cw_demod_get_audio_spectrum(CwDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (bins == SPEC_BINS) {
        std::memcpy(out_db, ctx->spec_db.data(), SPEC_BINS * sizeof(float));
        return;
    }
    for (int i = 0; i < bins; ++i) {
        int src = (i * SPEC_BINS) / bins;
        out_db[i] = ctx->spec_db[static_cast<size_t>(std::clamp(src, 0, SPEC_BINS - 1))];
    }
}

} // extern "C"
