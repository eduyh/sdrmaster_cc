#include "include/sstv_demod.h"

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
constexpr double FS = 48000.0;
constexpr double MS_SAMPLES = FS / 1000.0; // 48.0 samples/ms

class ComplexFir {
public:
    void design_lowpass(int taps, double cutoff_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(taps_, 0.0f);
        hist_.assign(taps_, Complex(0.0f, 0.0f));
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
        std::fill(hist_.begin(), hist_.end(), Complex(0.0f, 0.0f));
        pos_ = 0;
    }

    inline Complex process(const Complex &x) {
        hist_[pos_] = x;
        if (++pos_ >= taps_) pos_ = 0;
        Complex acc(0.0f, 0.0f);
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[idx] * coeffs_[k];
            if (--idx < 0) idx = taps_ - 1;
        }
        return acc;
    }

private:
    int taps_ = 0;
    std::vector<float> coeffs_;
    std::vector<Complex> hist_;
    int pos_ = 0;
};

struct SstvModeSpec {
    SstvModeId id;
    int vis;
    int width;
    int height;
    int total_lines; // line callback cycles (for PD120: 248 pairs -> 496 rows)
    double line_ms;
    double sync_ms;
    double porch_ms;
    double sep_ms;
    double scan_ms;
};

SstvModeSpec mode_spec(int mode_id) {
    switch (mode_id) {
    case SSTV_MODE_MARTIN_M1:
        return {SSTV_MODE_MARTIN_M1, 44, 320, 256, 256, 446.446, 4.862, 0.572, 0.572, 146.432};
    case SSTV_MODE_MARTIN_M2:
        return {SSTV_MODE_MARTIN_M2, 40, 320, 256, 256, 226.798, 4.862, 0.572, 0.572, 73.216};
    case SSTV_MODE_SCOTTIE_S1:
        return {SSTV_MODE_SCOTTIE_S1, 60, 320, 256, 256, 428.220, 9.0, 1.5, 1.5, 138.240};
    case SSTV_MODE_SCOTTIE_S2:
        return {SSTV_MODE_SCOTTIE_S2, 56, 320, 256, 256, 277.692, 9.0, 1.5, 1.5, 88.064};
    case SSTV_MODE_ROBOT_36:
        return {SSTV_MODE_ROBOT_36, 8, 320, 240, 240, 150.0, 9.0, 3.0, 4.5, 88.0};
    case SSTV_MODE_PD120:
        return {SSTV_MODE_PD120, 95, 640, 496, 248, 508.48, 20.0, 2.08, 0.0, 121.6};
    default:
        return {SSTV_MODE_MARTIN_M1, 44, 320, 256, 256, 446.446, 4.862, 0.572, 0.572, 146.432};
    }
}

int mode_from_vis(int vis7) {
    switch (vis7 & 0x7F) {
    case 44: return SSTV_MODE_MARTIN_M1;
    case 40: return SSTV_MODE_MARTIN_M2;
    case 60: return SSTV_MODE_SCOTTIE_S1;
    case 56: return SSTV_MODE_SCOTTIE_S2;
    case 8:  return SSTV_MODE_ROBOT_36;
    case 95: return SSTV_MODE_PD120;
    default: return 0;
    }
}

inline uint8_t freq_to_u8(double f_hz) {
    double v = (f_hz - 1500.0) / 800.0 * 255.0;
    return static_cast<uint8_t>(std::clamp(v, 0.0, 255.0));
}

inline uint8_t clamp_u8(double v) {
    return static_cast<uint8_t>(std::clamp(std::lround(v), 0L, 255L));
}

inline void ycrcb_to_rgb(uint8_t y, uint8_t cr, uint8_t cb, uint8_t &r, uint8_t &g, uint8_t &b) {
    double yf = static_cast<double>(y);
    double r_v = static_cast<double>(cr) - 128.0;
    double b_y = static_cast<double>(cb) - 128.0;
    r = clamp_u8(yf + 1.402 * r_v);
    g = clamp_u8(yf - 0.344136 * b_y - 0.714136 * r_v);
    b = clamp_u8(yf + 1.772 * b_y);
}

} // namespace

struct SstvDemodContext {
    std::mutex mutex;
    SstvLineCallback cb = nullptr;
    void *ud = nullptr;

    int mode_override = SSTV_MODE_AUTO;
    float slant_ppm = 0.0f;

    // FM discriminator
    double nco_phase = 0.0;
    ComplexFir lpf;
    Complex prev_z{0.0f, 0.0f};
    std::array<float, 5> freq_ma{};
    int ma_pos = 0;
    float inst_freq_hz = 1900.0f;

    // State machine
    enum class State {
        IDLE = 0,
        LEADER1 = 1,
        BREAK = 2,
        LEADER2 = 3,
        VIS_START = 4,
        VIS_BITS = 5,
        VIS_STOP = 6,
        RECEIVING = 7
    };
    State state = State::IDLE;
    int state_samples = 0;
    int active_mode = SSTV_MODE_AUTO;
    int vis_code = 0;
    int vis_bit_idx = 0;
    int vis_bit_samples = 0;
    double vis_freq_acc = 0.0;
    int vis_freq_cnt = 0;
    int vis_byte = 0;

    // Active image line buffer
    int current_line = 0;
    double line_sample_pos = 0.0;
    std::vector<double> ch_acc[4];
    std::vector<int> ch_cnt[4];
    std::vector<uint8_t> rgb_row;
    std::vector<uint8_t> rgb_row2;
    std::vector<uint8_t> r36_cr;
    std::vector<uint8_t> r36_cb;
    uint64_t images_decoded = 0;

    SstvDemodContext() {
        lpf.design_lowpass(41, 1100.0, FS);
        freq_ma.fill(1900.0f);
    }

    void reset_all() {
        nco_phase = 0.0;
        lpf.reset();
        prev_z = Complex(0.0f, 0.0f);
        freq_ma.fill(1900.0f);
        ma_pos = 0;
        inst_freq_hz = 1900.0f;
        state = State::IDLE;
        state_samples = 0;
        active_mode = SSTV_MODE_AUTO;
        vis_code = 0;
        current_line = 0;
        line_sample_pos = 0.0;
    }

    void begin_receive(int mode_id) {
        active_mode = mode_id;
        SstvModeSpec sp = mode_spec(mode_id);
        state = State::RECEIVING;
        current_line = 0;
        line_sample_pos = 0.0;
        for (int c = 0; c < 4; ++c) {
            ch_acc[c].assign(static_cast<size_t>(sp.width), 0.0);
            ch_cnt[c].assign(static_cast<size_t>(sp.width), 0);
        }
        rgb_row.assign(static_cast<size_t>(sp.width * 3), 0);
        rgb_row2.assign(static_cast<size_t>(sp.width * 3), 0);
        if (mode_id == SSTV_MODE_ROBOT_36) {
            r36_cr.assign(static_cast<size_t>(sp.width), 128);
            r36_cb.assign(static_cast<size_t>(sp.width), 128);
        }
    }

    void clear_line_accum() {
        for (int c = 0; c < 4; ++c) {
            std::fill(ch_acc[c].begin(), ch_acc[c].end(), 0.0);
            std::fill(ch_cnt[c].begin(), ch_cnt[c].end(), 0);
        }
    }

    inline void accum_pixel(int ch, double frac, float f_hz, int width) {
        if (frac < 0.0 || frac >= 1.0) return;
        int px = static_cast<int>(frac * width);
        if (px >= 0 && px < width) {
            ch_acc[ch][static_cast<size_t>(px)] += static_cast<double>(f_hz);
            ch_cnt[ch][static_cast<size_t>(px)] += 1;
        }
    }

    inline uint8_t sample_ch_u8(int ch, int px) const {
        int cnt = ch_cnt[ch][static_cast<size_t>(px)];
        if (cnt > 0) {
            return freq_to_u8(ch_acc[ch][static_cast<size_t>(px)] / static_cast<double>(cnt));
        }
        // Nearest neighbor fallback for very sparse pixels
        if (px > 0 && ch_cnt[ch][static_cast<size_t>(px - 1)] > 0) {
            return freq_to_u8(ch_acc[ch][static_cast<size_t>(px - 1)] / static_cast<double>(ch_cnt[ch][static_cast<size_t>(px - 1)]));
        }
        return 0;
    }

    void finish_line(const SstvModeSpec &sp) {
        const int w = sp.width;
        if (active_mode == SSTV_MODE_MARTIN_M1 || active_mode == SSTV_MODE_MARTIN_M2 ||
            active_mode == SSTV_MODE_SCOTTIE_S1 || active_mode == SSTV_MODE_SCOTTIE_S2) {
            // ch0 = G, ch1 = B, ch2 = R
            for (int x = 0; x < w; ++x) {
                uint8_t g = sample_ch_u8(0, x);
                uint8_t b = sample_ch_u8(1, x);
                uint8_t r = sample_ch_u8(2, x);
                rgb_row[static_cast<size_t>(x * 3)] = r;
                rgb_row[static_cast<size_t>(x * 3 + 1)] = g;
                rgb_row[static_cast<size_t>(x * 3 + 2)] = b;
            }
            if (cb) cb(rgb_row.data(), w, current_line, sp.height, active_mode, ud);
        } else if (active_mode == SSTV_MODE_ROBOT_36) {
            bool is_even = (current_line & 1) == 0;
            for (int x = 0; x < w; ++x) {
                uint8_t y = sample_ch_u8(0, x);
                uint8_t c = sample_ch_u8(1, x);
                if (is_even) r36_cr[static_cast<size_t>(x)] = c;
                else r36_cb[static_cast<size_t>(x)] = c;
                uint8_t r = 0, g = 0, b = 0;
                ycrcb_to_rgb(y, r36_cr[static_cast<size_t>(x)], r36_cb[static_cast<size_t>(x)], r, g, b);
                rgb_row[static_cast<size_t>(x * 3)] = r;
                rgb_row[static_cast<size_t>(x * 3 + 1)] = g;
                rgb_row[static_cast<size_t>(x * 3 + 2)] = b;
            }
            if (cb) cb(rgb_row.data(), w, current_line, sp.height, active_mode, ud);
        } else if (active_mode == SSTV_MODE_PD120) {
            // ch0 = Y0, ch1 = Cr, ch2 = Cb, ch3 = Y1
            for (int x = 0; x < w; ++x) {
                uint8_t y0 = sample_ch_u8(0, x);
                uint8_t cr = sample_ch_u8(1, x);
                uint8_t cb_v = sample_ch_u8(2, x);
                uint8_t y1 = sample_ch_u8(3, x);
                uint8_t r = 0, g = 0, b = 0;
                ycrcb_to_rgb(y0, cr, cb_v, r, g, b);
                rgb_row[static_cast<size_t>(x * 3)] = r;
                rgb_row[static_cast<size_t>(x * 3 + 1)] = g;
                rgb_row[static_cast<size_t>(x * 3 + 2)] = b;
                ycrcb_to_rgb(y1, cr, cb_v, r, g, b);
                rgb_row2[static_cast<size_t>(x * 3)] = r;
                rgb_row2[static_cast<size_t>(x * 3 + 1)] = g;
                rgb_row2[static_cast<size_t>(x * 3 + 2)] = b;
            }
            if (cb) {
                cb(rgb_row.data(), w, current_line * 2, sp.height, active_mode, ud);
                cb(rgb_row2.data(), w, current_line * 2 + 1, sp.height, active_mode, ud);
            }
        }
        clear_line_accum();
        current_line++;
        if (current_line >= sp.total_lines) {
            images_decoded++;
            state = State::IDLE;
            state_samples = 0;
        }
    }

    void process_sample(float x) {
        nco_phase += TWO_PI * (-1900.0) / FS;
        if (nco_phase > M_PI) nco_phase -= TWO_PI;
        else if (nco_phase < -M_PI) nco_phase += TWO_PI;
        Complex mixed(x * static_cast<float>(std::cos(nco_phase)),
                      x * static_cast<float>(std::sin(nco_phase)));
        Complex z = lpf.process(mixed);
        Complex d = z * std::conj(prev_z);
        prev_z = z;
        float df = std::atan2(d.imag(), d.real()) * static_cast<float>(FS / TWO_PI);
        float raw_f = 1900.0f + df;
        raw_f = std::clamp(raw_f, 800.0f, 2800.0f);
        freq_ma[static_cast<size_t>(ma_pos)] = raw_f;
        ma_pos = (ma_pos + 1) % static_cast<int>(freq_ma.size());
        float sum = 0.0f;
        for (float v : freq_ma) sum += v;
        float f = sum / static_cast<float>(freq_ma.size());
        inst_freq_hz = f;

        if (state == State::RECEIVING) {
            SstvModeSpec sp = mode_spec(active_mode);
            const double scale = MS_SAMPLES * (1.0 + static_cast<double>(slant_ppm) * 1e-6);
            double t_ms = line_sample_pos / scale;

            if (active_mode == SSTV_MODE_MARTIN_M1 || active_mode == SSTV_MODE_MARTIN_M2) {
                double t_g0 = sp.sync_ms + sp.porch_ms;
                double t_g1 = t_g0 + sp.scan_ms;
                double t_b0 = t_g1 + sp.sep_ms;
                double t_b1 = t_b0 + sp.scan_ms;
                double t_r0 = t_b1 + sp.sep_ms;
                double t_r1 = t_r0 + sp.scan_ms;
                if (t_ms >= t_g0 && t_ms < t_g1) accum_pixel(0, (t_ms - t_g0) / sp.scan_ms, f, sp.width);
                else if (t_ms >= t_b0 && t_ms < t_b1) accum_pixel(1, (t_ms - t_b0) / sp.scan_ms, f, sp.width);
                else if (t_ms >= t_r0 && t_ms < t_r1) accum_pixel(2, (t_ms - t_r0) / sp.scan_ms, f, sp.width);
                line_sample_pos += 1.0;
                if (t_ms >= sp.line_ms) {
                    line_sample_pos -= sp.line_ms * scale;
                    finish_line(sp);
                }
            } else if (active_mode == SSTV_MODE_SCOTTIE_S1 || active_mode == SSTV_MODE_SCOTTIE_S2) {
                double init_sync = (current_line == 0) ? sp.sync_ms : 0.0;
                double t = t_ms - init_sync;
                double t_g0 = sp.sep_ms;
                double t_g1 = t_g0 + sp.scan_ms;
                double t_b0 = t_g1 + sp.sep_ms;
                double t_b1 = t_b0 + sp.scan_ms;
                double t_r0 = t_b1 + sp.sync_ms + sp.porch_ms;
                double t_r1 = t_r0 + sp.scan_ms;
                if (t >= t_g0 && t < t_g1) accum_pixel(0, (t - t_g0) / sp.scan_ms, f, sp.width);
                else if (t >= t_b0 && t < t_b1) accum_pixel(1, (t - t_b0) / sp.scan_ms, f, sp.width);
                else if (t >= t_r0 && t < t_r1) accum_pixel(2, (t - t_r0) / sp.scan_ms, f, sp.width);
                line_sample_pos += 1.0;
                if (t >= sp.line_ms) {
                    line_sample_pos -= (init_sync + sp.line_ms) * scale;
                    finish_line(sp);
                }
            } else if (active_mode == SSTV_MODE_ROBOT_36) {
                double t_y0 = sp.sync_ms + sp.porch_ms;
                double t_y1 = t_y0 + sp.scan_ms; // 88.0 ms
                double t_c0 = t_y1 + sp.sep_ms + 1.5; // sep 4.5 + porch 1.5
                double t_c1 = t_c0 + 44.0;
                if (t_ms >= t_y0 && t_ms < t_y1) accum_pixel(0, (t_ms - t_y0) / sp.scan_ms, f, sp.width);
                else if (t_ms >= t_c0 && t_ms < t_c1) accum_pixel(1, (t_ms - t_c0) / 44.0, f, sp.width);
                line_sample_pos += 1.0;
                if (t_ms >= sp.line_ms) {
                    line_sample_pos -= sp.line_ms * scale;
                    finish_line(sp);
                }
            } else if (active_mode == SSTV_MODE_PD120) {
                double t0 = sp.sync_ms + sp.porch_ms;
                double t1 = t0 + sp.scan_ms;
                double t2 = t1 + sp.scan_ms;
                double t3 = t2 + sp.scan_ms;
                double t4 = t3 + sp.scan_ms;
                if (t_ms >= t0 && t_ms < t1) accum_pixel(0, (t_ms - t0) / sp.scan_ms, f, sp.width);
                else if (t_ms >= t1 && t_ms < t2) accum_pixel(1, (t_ms - t1) / sp.scan_ms, f, sp.width);
                else if (t_ms >= t2 && t_ms < t3) accum_pixel(2, (t_ms - t2) / sp.scan_ms, f, sp.width);
                else if (t_ms >= t3 && t_ms < t4) accum_pixel(3, (t_ms - t3) / sp.scan_ms, f, sp.width);
                line_sample_pos += 1.0;
                if (t_ms >= sp.line_ms) {
                    line_sample_pos -= sp.line_ms * scale;
                    finish_line(sp);
                }
            }
            return;
        }

        // VIS detection state machine
        const bool is_1900 = (f >= 1800.0f && f <= 2000.0f);
        const bool is_1200 = (f >= 1080.0f && f <= 1320.0f);
        const bool is_trans = (f > 1320.0f && f < 1800.0f);

        switch (state) {
        case State::IDLE:
            if (is_1900) {
                if (++state_samples >= static_cast<int>(120 * MS_SAMPLES)) {
                    state = State::LEADER1;
                    state_samples = 0;
                }
            } else {
                state_samples = 0;
            }
            break;

        case State::LEADER1:
            if (is_1200) {
                state = State::BREAK;
                state_samples = 1;
            } else if (!is_1900) {
                if (++state_samples > static_cast<int>(15 * MS_SAMPLES)) {
                    state = State::IDLE;
                    state_samples = 0;
                }
            } else {
                state_samples = 0;
            }
            break;

        case State::BREAK:
            if (is_1200) {
                state_samples++;
                if (state_samples > static_cast<int>(25 * MS_SAMPLES)) {
                    state = State::IDLE;
                    state_samples = 0;
                }
            } else if (is_1900 && state_samples >= static_cast<int>(5 * MS_SAMPLES)) {
                state = State::LEADER2;
                state_samples = 1;
            } else if (is_trans) {
                // Allow FM discriminator transition edge between 1200 Hz and 1900 Hz
            } else {
                state = State::IDLE;
                state_samples = 0;
            }
            break;

        case State::LEADER2:
            if (is_1900) {
                state_samples++;
            } else if (is_1200 && state_samples >= static_cast<int>(120 * MS_SAMPLES)) {
                state = State::VIS_START;
                state_samples = 1;
            } else if (is_trans) {
                // Allow FM discriminator transition edge between 1900 Hz and 1200 Hz
            } else {
                state = State::IDLE;
                state_samples = 0;
            }
            break;

        case State::VIS_START:
            state_samples++;
            if (state_samples >= static_cast<int>(30 * MS_SAMPLES)) {
                state = State::VIS_BITS;
                vis_bit_idx = 0;
                vis_bit_samples = 0;
                vis_freq_acc = 0.0;
                vis_freq_cnt = 0;
                vis_byte = 0;
            }
            break;

        case State::VIS_BITS:
            vis_bit_samples++;
            if (vis_bit_samples >= static_cast<int>(5 * MS_SAMPLES) &&
                vis_bit_samples < static_cast<int>(25 * MS_SAMPLES)) {
                vis_freq_acc += static_cast<double>(f);
                vis_freq_cnt++;
            }
            if (vis_bit_samples >= static_cast<int>(30 * MS_SAMPLES)) {
                double avg = vis_freq_cnt > 0 ? (vis_freq_acc / vis_freq_cnt) : 1300.0;
                int bit = (avg < 1200.0) ? 1 : 0; // 1100 Hz = 1, 1300 Hz = 0
                vis_byte |= (bit << vis_bit_idx);
                vis_bit_idx++;
                vis_bit_samples = 0;
                vis_freq_acc = 0.0;
                vis_freq_cnt = 0;
                if (vis_bit_idx >= 8) {
                    state = State::VIS_STOP;
                    state_samples = 0;
                }
            }
            break;

        case State::VIS_STOP:
            state_samples++;
            if (state_samples >= static_cast<int>(30 * MS_SAMPLES)) {
                vis_code = vis_byte & 0x7F;
                int detected = mode_from_vis(vis_code);
                int target = (mode_override != SSTV_MODE_AUTO) ? mode_override : detected;
                if (target != 0) {
                    begin_receive(target);
                } else {
                    state = State::IDLE;
                    state_samples = 0;
                }
            }
            break;

        case State::RECEIVING:
            break;
        }
    }
};

extern "C" {

SstvDemodContext *sstv_demod_create(void) {
    return new SstvDemodContext();
}

void sstv_demod_destroy(SstvDemodContext *ctx) {
    delete ctx;
}

void sstv_demod_reset(SstvDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_all();
}

void sstv_demod_configure(SstvDemodContext *ctx, int mode_override, float slant_ppm) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->mode_override = mode_override;
    ctx->slant_ppm = std::clamp(slant_ppm, -2000.0f, 2000.0f);
}

void sstv_demod_force_start(SstvDemodContext *ctx, int mode_id) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int m = (mode_id >= SSTV_MODE_MARTIN_M1 && mode_id <= SSTV_MODE_PD120)
        ? mode_id
        : (ctx->mode_override != SSTV_MODE_AUTO ? ctx->mode_override : SSTV_MODE_MARTIN_M1);
    ctx->begin_receive(m);
}

void sstv_demod_force_stop(SstvDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->state = SstvDemodContext::State::IDLE;
    ctx->state_samples = 0;
}

void sstv_demod_set_callback(SstvDemodContext *ctx, SstvLineCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void sstv_demod_feed_audio_48k(SstvDemodContext *ctx, const float *mono, int count) {
    if (!ctx || !mono || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (int i = 0; i < count; ++i) {
        ctx->process_sample(mono[i]);
    }
}

void sstv_demod_get_status(SstvDemodContext *ctx, SstvStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (ctx->state == SstvDemodContext::State::RECEIVING) out->state = 3;
    else if (ctx->state == SstvDemodContext::State::VIS_START ||
             ctx->state == SstvDemodContext::State::VIS_BITS ||
             ctx->state == SstvDemodContext::State::VIS_STOP) out->state = 2;
    else if (ctx->state != SstvDemodContext::State::IDLE) out->state = 1;
    else out->state = 0;

    out->active_mode = ctx->active_mode;
    if (ctx->active_mode != 0) {
        auto sp = mode_spec(ctx->active_mode);
        out->width = sp.width;
        out->height = sp.height;
        out->current_line = (ctx->active_mode == SSTV_MODE_PD120) ? (ctx->current_line * 2) : ctx->current_line;
    }
    out->vis_code = ctx->vis_code;
    out->inst_freq_hz = ctx->inst_freq_hz;
    out->images_decoded = ctx->images_decoded;
}

} // extern "C"
