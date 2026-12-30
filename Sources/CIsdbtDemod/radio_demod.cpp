#include "include/radio_demod.h"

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
constexpr double AUDIO_FS = 48000.0;
constexpr double INTERM_FS = 256000.0; // 2048000 / 8
constexpr int SPEC_FFT = 1024;         // 250 Hz / bin across +/- 128 kHz
constexpr int SPEC_LOG2 = 10;

template <typename T>
class FirFilter {
public:
    void design_lowpass(int taps, double cutoff_hz, double sample_rate_hz) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(static_cast<size_t>(taps_), 0.0f);
        hist_.assign(static_cast<size_t>(taps_), T{});
        pos_ = 0;

        double fc = std::clamp(cutoff_hz / sample_rate_hz, 0.0005, 0.48);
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
        if (sum > 0.0) {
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

} // namespace

struct RadioDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    double if_hz = 250000.0;
    RadioModulation mod = RADIO_MOD_WFM;
    bool stereo_enabled = true;
    float bandwidth_hz = 110000.0f;
    float squelch_dbfs = -120.0f; // <= -115 disables squelch

    RadioAudioCallback audio_cb = nullptr;
    void *audio_ud = nullptr;

    // Input mixer NCO (wide stage1 LPF preserves full +/- 128 kHz spectrum)
    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf; // 2048k -> 256k (+/- 115 kHz)
    FirFilter<Complex> ch_lpf;     // Narrowband channel filter @ 256k
    int decim1_count = 0;

    // Intermediate (256 kHz) state
    Complex prev_iq{1.0f, 0.0f};
    FirFilter<float> lpr_lpf;          // L+R 15 kHz @ 256k
    FirFilter<float> lmr_lpf;          // L-R 15 kHz @ 256k
    FirFilter<float> am_lpf;           // AM audio LPF @ 256k
    FirFilter<float> nfm_audio_lpf;    // NFM audio LPF 3.2 kHz @ 256k
    FirFilter<Complex> ssb_stage2_lpf; // 256k -> 48k
    FirFilter<Complex> ssb_filt;       // SSB +/- 1.2 kHz @ 48k

    // 19 kHz stereo pilot PLL (2nd-order)
    double pilot_phase = 0.0;
    double pilot_freq_rad = TWO_PI * 19000.0 / INTERM_FS;
    float pilot_level_ema = 0.0f;
    float stereo_blend = 0.0f;
    float pilot_bp_state1 = 0.0f;
    float pilot_bp_state2 = 0.0f;
    float pilot_bp_a1 = 0.0f;
    float pilot_bp_a2 = 0.0f;
    float pilot_bp_b0 = 0.0f;

    // Resampler 256 kHz -> 48 kHz
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / AUDIO_FS; // 5.333333...
    float prev_lpr = 0.0f, cur_lpr = 0.0f;
    float prev_lmr = 0.0f, cur_lmr = 0.0f;
    float prev_am = 0.0f, cur_am = 0.0f;
    float prev_nfm = 0.0f, cur_nfm = 0.0f;
    Complex prev_ssb_c{0.0f, 0.0f}, cur_ssb_c{0.0f, 0.0f};

    // 50 us de-emphasis @ 48 kHz (Japan standard)
    float deemph_alpha = static_cast<float>((1.0 / AUDIO_FS) / (50e-6 + 1.0 / AUDIO_FS));
    float deemph_l = 0.0f;
    float deemph_r = 0.0f;

    // AM/SSB/NFM DC blocker, AGC & squelch
    float dc_prev_in = 0.0f;
    float dc_prev_out = 0.0f;
    float agc_gain = 1.0f;
    bool linear_agc = false;
    float linear_rms_ema = 1e-8f;
    int linear_warmup_samples = 0;
    double ssb_shift_phase = 0.0;
    bool squelch_open = true;
    float sql_gain = 1.0f;

    // Audio output batch
    std::array<float, 1024 * 2> audio_buf{};
    int audio_frames = 0;

    // Telemetry & 1024-bin RF spectrum
    float sig_pwr_ema = 1e-6f;
    float sig_dbfs = -90.0f;
    float ch_pwr_ema = 1e-6f;
    float ch_dbfs = -90.0f;
    float snr_db = 0.0f;
    float audio_peak = 0.0f;
    bool stereo_locked = false;

    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    int spec_pos = 0;
    int spec_counter = 0;
    bool spec_fresh = true;
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};

    RadioDemodContext() {
        spec_fft = vDSP_create_fftsetup(SPEC_LOG2, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        setup_pilot_bp();
        configure_filters();
    }

    ~RadioDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void setup_pilot_bp() {
        double w0 = TWO_PI * 19000.0 / INTERM_FS;
        double q = 18.0;
        double alpha = std::sin(w0) / (2.0 * q);
        double a0 = 1.0 + alpha;
        pilot_bp_b0 = static_cast<float>(alpha / a0);
        pilot_bp_a1 = static_cast<float>((-2.0 * std::cos(w0)) / a0);
        pilot_bp_a2 = static_cast<float>((1.0 - alpha) / a0);
    }

    void configure_filters() {
        // Keep stage1 wide so 1024-pt RF waterfall always shows the full +/- 128 kHz span
        stage1_lpf.design_lowpass(63, 115000.0, in_fs);
        double ch_cut = 110000.0;
        int ch_taps = 63;
        if (mod == RADIO_MOD_AM) {
            ch_cut = std::clamp<double>(bandwidth_hz, 2400.0, 12000.0);
        } else if (mod == RADIO_MOD_USB || mod == RADIO_MOD_LSB) {
            ch_cut = std::clamp<double>(bandwidth_hz * 1.6, 4800.0, 16000.0);
            ch_taps = 95;
        } else if (mod == RADIO_MOD_NFM) {
            ch_cut = std::clamp<double>(bandwidth_hz * 0.6, 5000.0, 12500.0);
        }
        ch_lpf.design_lowpass(ch_taps, ch_cut, INTERM_FS);
        lpr_lpf.design_lowpass(47, 15000.0, INTERM_FS);
        lmr_lpf.design_lowpass(47, 15000.0, INTERM_FS);
        double am_cut = std::clamp<double>(bandwidth_hz, 2400.0, 12000.0);
        am_lpf.design_lowpass(47, am_cut, INTERM_FS);
        nfm_audio_lpf.design_lowpass(47, 3200.0, INTERM_FS);
        ssb_stage2_lpf.design_lowpass(47, 16000.0, INTERM_FS);
        double ssb_half_bw = (bandwidth_hz >= 2800.0f) ? 1450.0 : std::clamp<double>(bandwidth_hz * 0.5, 900.0, 1600.0);
        int ssb_taps = (bandwidth_hz >= 2800.0f) ? 191 : 127;
        ssb_filt.design_lowpass(ssb_taps, ssb_half_bw, AUDIO_FS);
        resample_step = INTERM_FS / AUDIO_FS;
    }

    void reset_state() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        ch_lpf.reset();
        decim1_count = 0;
        prev_iq = Complex(1.0f, 0.0f);
        lpr_lpf.reset();
        lmr_lpf.reset();
        am_lpf.reset();
        nfm_audio_lpf.reset();
        ssb_stage2_lpf.reset();
        ssb_filt.reset();
        pilot_phase = 0.0;
        pilot_freq_rad = TWO_PI * 19000.0 / INTERM_FS;
        pilot_level_ema = 0.0f;
        stereo_blend = 0.0f;
        pilot_bp_state1 = 0.0f;
        pilot_bp_state2 = 0.0f;
        resample_pos = 0.0;
        prev_lpr = cur_lpr = 0.0f;
        prev_lmr = cur_lmr = 0.0f;
        prev_am = cur_am = 0.0f;
        prev_nfm = cur_nfm = 0.0f;
        prev_ssb_c = cur_ssb_c = Complex(0.0f, 0.0f);
        deemph_l = deemph_r = 0.0f;
        dc_prev_in = dc_prev_out = 0.0f;
        agc_gain = 1.0f;
        linear_rms_ema = 1e-8f;
        linear_warmup_samples = 0;
        ssb_shift_phase = 0.0;
        audio_frames = 0;
        stereo_locked = false;
        audio_peak = 0.0f;
        ch_pwr_ema = 1e-6f;
        ch_dbfs = -90.0f;
        spec_fresh = true;
        squelch_open = (squelch_dbfs <= -115.0f);
        sql_gain = squelch_open ? 1.0f : 0.0f;
    }

    void flush_audio() {
        if (audio_frames > 0 && audio_cb) {
            audio_cb(audio_buf.data(), audio_frames, audio_ud);
        }
        audio_frames = 0;
    }

    void emit_stereo(float l, float r) {
        // Smooth squelch gate (~14 ms ramp @ 48 kHz)
        float target_sql = squelch_open ? 1.0f : 0.0f;
        if (sql_gain < target_sql) {
            sql_gain = std::min(target_sql, sql_gain + 0.0015f);
        } else if (sql_gain > target_sql) {
            sql_gain = std::max(target_sql, sql_gain - 0.0015f);
        }
        l = std::clamp(l * sql_gain, -0.98f, 0.98f);
        r = std::clamp(r * sql_gain, -0.98f, 0.98f);
        float pk = std::max(std::fabs(l), std::fabs(r));
        audio_peak = std::max(pk, audio_peak * 0.999f);
        audio_buf[static_cast<size_t>(audio_frames * 2)] = l;
        audio_buf[static_cast<size_t>(audio_frames * 2 + 1)] = r;
        if (++audio_frames >= 1024) {
            flush_audio();
        }
    }

    void update_spectrum() {
        for (int i = 0; i < SPEC_FFT; ++i) {
            int idx = (spec_pos + i) & (SPEC_FFT - 1);
            fft_re[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].real() * spec_win[static_cast<size_t>(i)];
            fft_im[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].imag() * spec_win[static_cast<size_t>(i)];
        }
        DSPSplitComplex sp{fft_re.data(), fft_im.data()};
        vDSP_fft_zip(spec_fft, &sp, 1, SPEC_LOG2, FFT_FORWARD);

        constexpr int HALF = SPEC_FFT / 2;
        constexpr float HZ_PER_BIN = static_cast<float>(INTERM_FS / SPEC_FFT); // 250 Hz
        const int sig_half_bins = std::clamp(static_cast<int>(std::min(bandwidth_hz, 20000.0f) / HZ_PER_BIN), 8, 80);

        float center_peak = -120.0f;
        float noise_sum = 0.0f;
        int noise_cnt = 0;
        for (int i = 0; i < SPEC_FFT; ++i) {
            int src = (i + HALF) & (SPEC_FFT - 1); // fftshift
            float re = fft_re[static_cast<size_t>(src)];
            float im = fft_im[static_cast<size_t>(src)];
            float pwr = (re * re + im * im) / (SPEC_FFT * SPEC_FFT * 0.25f);
            float db = 10.0f * std::log10(std::max(pwr, 1e-10f));
            spec_db[static_cast<size_t>(i)] = spec_fresh ? db : (0.72f * spec_db[static_cast<size_t>(i)] + 0.28f * db);

            int dist = std::abs(i - HALF);
            if (dist <= sig_half_bins) {
                if (spec_db[static_cast<size_t>(i)] > center_peak) center_peak = spec_db[static_cast<size_t>(i)];
            } else if (i < 160 || i >= SPEC_FFT - 160) {
                noise_sum += spec_db[static_cast<size_t>(i)];
                noise_cnt++;
            }
        }
        float floor_db = (noise_cnt > 0) ? (noise_sum / static_cast<float>(noise_cnt)) : -90.0f;
        snr_db = std::max(0.0f, center_peak - floor_db);
        spec_fresh = false;
    }

    void update_squelch_from_channel(float pwr) {
        ch_pwr_ema += 0.004f * (pwr - ch_pwr_ema);
        ch_dbfs = 10.0f * std::log10(std::max(ch_pwr_ema, 1e-10f));
        if (squelch_dbfs <= -115.0f) {
            squelch_open = true;
        } else if (!squelch_open && ch_dbfs >= squelch_dbfs) {
            squelch_open = true;
        } else if (squelch_open && ch_dbfs < squelch_dbfs - 2.0f) {
            squelch_open = false;
        }
    }

    void process_interm_sample(Complex raw_s) {
        // Spectrum always observes full +/- 128 kHz pre-channel-filter signal
        spec_ring[static_cast<size_t>(spec_pos)] = raw_s;
        spec_pos = (spec_pos + 1) & (SPEC_FFT - 1);
        if (++spec_counter >= 10240) { // ~25 Hz spectrum update @ 256 kHz
            spec_counter = 0;
            update_spectrum();
        }

        // Channel-filtered signal for demodulation and squelch power metering
        Complex s = (mod == RADIO_MOD_WFM) ? raw_s : ch_lpf.process(raw_s);
        update_squelch_from_channel(std::norm(s));

        if (mod == RADIO_MOD_WFM) {
            Complex prod = s * std::conj(prev_iq);
            prev_iq = s;
            float angle = std::atan2(prod.imag(), prod.real());
            float mpx = angle * static_cast<float>(INTERM_FS / (TWO_PI * 75000.0));

            float pilot_bp = pilot_bp_b0 * mpx + pilot_bp_state1;
            pilot_bp_state1 = -pilot_bp_a1 * pilot_bp + pilot_bp_state2;
            pilot_bp_state2 = -pilot_bp_a2 * pilot_bp - pilot_bp_b0 * mpx;

            const double cur_pilot_phase = pilot_phase;
            float p_sin = static_cast<float>(std::sin(cur_pilot_phase));
            float p_cos = static_cast<float>(std::cos(cur_pilot_phase));
            float err = pilot_bp * p_cos;
            pilot_freq_rad += 0.00015 * err;
            pilot_freq_rad = std::clamp(
                pilot_freq_rad,
                TWO_PI * 18980.0 / INTERM_FS,
                TWO_PI * 19020.0 / INTERM_FS
            );
            pilot_phase += pilot_freq_rad + 0.025 * err;
            if (pilot_phase >= TWO_PI) pilot_phase -= TWO_PI;
            else if (pilot_phase < 0.0) pilot_phase += TWO_PI;

            float inst_pilot = std::fabs(pilot_bp * p_sin) * 2.0f;
            pilot_level_ema += 0.002f * (inst_pilot - pilot_level_ema);
            stereo_locked = (pilot_level_ema > 0.035f);
            float target_blend = (stereo_enabled && stereo_locked) ? 1.0f : 0.0f;
            stereo_blend += 0.001f * (target_blend - stereo_blend);

            float lpr = lpr_lpf.process(mpx);
            float carrier_38k = static_cast<float>(2.0 * std::sin(2.0 * cur_pilot_phase));
            float lmr = lmr_lpf.process(mpx * carrier_38k);

            prev_lpr = cur_lpr;
            cur_lpr = lpr;
            prev_lmr = cur_lmr;
            cur_lmr = lmr;

            while (resample_pos < 1.0) {
                float mu = static_cast<float>(resample_pos);
                float slpr = prev_lpr + mu * (cur_lpr - prev_lpr);
                float slmr = prev_lmr + mu * (cur_lmr - prev_lmr);
                float l = slpr + stereo_blend * slmr;
                float r = slpr - stereo_blend * slmr;
                deemph_l += deemph_alpha * (l - deemph_l);
                deemph_r += deemph_alpha * (r - deemph_r);
                emit_stereo(deemph_l * 0.7f, deemph_r * 0.7f);
                resample_pos += resample_step;
            }
            resample_pos -= 1.0;
        } else if (mod == RADIO_MOD_AM) {
            float mag = std::abs(s);
            float flt = am_lpf.process(mag);
            prev_am = cur_am;
            cur_am = flt;
            while (resample_pos < 1.0) {
                float mu = static_cast<float>(resample_pos);
                float x = prev_am + mu * (cur_am - prev_am);
                float y = x - dc_prev_in + 0.996f * dc_prev_out;
                dc_prev_in = x;
                dc_prev_out = y;
                float level = std::fabs(y * agc_gain);
                if (level > 0.4f) agc_gain *= 0.995f;
                else agc_gain = std::min(agc_gain * 1.0005f, 80.0f);
                float out = std::tanh(y * agc_gain) * 0.75f;
                emit_stereo(out, out);
                resample_pos += resample_step;
            }
            resample_pos -= 1.0;
        } else if (mod == RADIO_MOD_NFM) {
            Complex prod = s * std::conj(prev_iq);
            prev_iq = s;
            float angle = std::atan2(prod.imag(), prod.real());
            float demod = angle * static_cast<float>(INTERM_FS / (TWO_PI * 5000.0));
            float flt = nfm_audio_lpf.process(demod);
            prev_nfm = cur_nfm;
            cur_nfm = flt;
            while (resample_pos < 1.0) {
                float mu = static_cast<float>(resample_pos);
                float x = prev_nfm + mu * (cur_nfm - prev_nfm);
                float y = x - dc_prev_in + 0.995f * dc_prev_out;
                dc_prev_in = x;
                dc_prev_out = y;
                float out = std::tanh(y * 0.85f) * 0.75f;
                emit_stereo(out, out);
                resample_pos += resample_step;
            }
            resample_pos -= 1.0;
        } else {
            // SSB (USB / LSB)
            Complex c = ssb_stage2_lpf.process(s);
            prev_ssb_c = cur_ssb_c;
            cur_ssb_c = c;
            double mag_shift = (bandwidth_hz >= 2800.0f) ? 1600.0 : 1500.0;
            double shift_hz = (mod == RADIO_MOD_USB) ? -mag_shift : mag_shift;
            double shift_step = TWO_PI * shift_hz / AUDIO_FS;
            while (resample_pos < 1.0) {
                float mu = static_cast<float>(resample_pos);
                Complex cs = prev_ssb_c + mu * (cur_ssb_c - prev_ssb_c);
                ssb_shift_phase += shift_step;
                if (ssb_shift_phase > M_PI) ssb_shift_phase -= TWO_PI;
                else if (ssb_shift_phase < -M_PI) ssb_shift_phase += TWO_PI;
                Complex rot(static_cast<float>(std::cos(ssb_shift_phase)),
                            static_cast<float>(std::sin(ssb_shift_phase)));
                Complex shifted = ssb_filt.process(cs * rot);
                Complex back = shifted * std::conj(rot);
                float y = back.real();
                float out;
                if (linear_agc) {
                    // Fast 150 ms warmup, then slow ~0.7 s RMS linear AGC with zero soft-clipping IMD
                    float p = y * y;
                    if (linear_warmup_samples < 7200) {
                        linear_warmup_samples++;
                        linear_rms_ema += 0.01f * (p - linear_rms_ema);
                    } else {
                        linear_rms_ema += 0.00003f * (p - linear_rms_ema);
                    }
                    float target_gain = std::clamp(0.22f / std::sqrt(std::max(linear_rms_ema, 1e-12f)), 0.1f, 8000.0f);
                    float g_alpha = (linear_warmup_samples < 7200) ? 0.01f : 0.0005f;
                    agc_gain += g_alpha * (target_gain - agc_gain);
                    out = std::clamp(y * agc_gain, -0.98f, 0.98f);
                } else {
                    float level = std::fabs(y * agc_gain);
                    if (level > 0.45f) agc_gain *= 0.995f;
                    else agc_gain = std::min(agc_gain * 1.0004f, 120.0f);
                    out = std::tanh(y * agc_gain) * 0.75f;
                }
                emit_stereo(out, out);
                resample_pos += resample_step;
            }
            resample_pos -= 1.0;
        }
    }
};

extern "C" {

RadioDemodContext *radio_demod_create(void) {
    return new RadioDemodContext();
}

void radio_demod_destroy(RadioDemodContext *ctx) {
    delete ctx;
}

void radio_demod_reset(RadioDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
}

void radio_demod_configure(
    RadioDemodContext *ctx,
    double sample_rate_hz,
    double if_freq_hz,
    RadioModulation mod,
    bool stereo_enabled,
    float bandwidth_hz
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    bool changed = (std::fabs(ctx->in_fs - sample_rate_hz) > 1.0 ||
                    ctx->mod != mod ||
                    std::fabs(ctx->bandwidth_hz - bandwidth_hz) > 10.0f);
    ctx->in_fs = sample_rate_hz > 1000.0 ? sample_rate_hz : 2048000.0;
    ctx->if_hz = if_freq_hz;
    ctx->mod = mod;
    ctx->stereo_enabled = stereo_enabled;
    ctx->bandwidth_hz = bandwidth_hz;
    if (changed) {
        ctx->configure_filters();
        ctx->reset_state();
    }
}

void radio_demod_set_squelch(RadioDemodContext *ctx, float squelch_dbfs) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->squelch_dbfs = squelch_dbfs;
    if (squelch_dbfs <= -115.0f) {
        ctx->squelch_open = true;
    }
}

void radio_demod_set_linear_agc(RadioDemodContext *ctx, bool enabled) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->linear_agc = enabled;
    ctx->linear_rms_ema = 1e-8f;
    ctx->linear_warmup_samples = 0;
    ctx->agc_gain = 1.0f;
}

void radio_demod_clear_spectrum(RadioDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->spec_fresh = true;
    ctx->spec_counter = 0;
}

void radio_demod_set_audio_callback(RadioDemodContext *ctx, RadioAudioCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->audio_cb = cb;
    ctx->audio_ud = userdata;
}

void radio_demod_feed_iq_u8(RadioDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);

    const size_t n = byte_len / 2;
    const double step = TWO_PI * (-ctx->if_hz) / ctx->in_fs;
    constexpr float SCALE = 1.0f / 127.5f;

    for (size_t i = 0; i < n; ++i) {
        float re = (static_cast<float>(iq[2 * i]) - 127.5f) * SCALE;
        float im = (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE;
        Complex s(re, im);

        float p = std::norm(s);
        ctx->sig_pwr_ema += 0.002f * (p - ctx->sig_pwr_ema);
        if ((i & 511) == 0) {
            ctx->sig_dbfs = 10.0f * std::log10(std::max(ctx->sig_pwr_ema, 1e-10f));
        }

        ctx->nco_phase += step;
        if (ctx->nco_phase > M_PI) ctx->nco_phase -= TWO_PI;
        else if (ctx->nco_phase < -M_PI) ctx->nco_phase += TWO_PI;
        Complex rot(static_cast<float>(std::cos(ctx->nco_phase)),
                    static_cast<float>(std::sin(ctx->nco_phase)));
        ctx->stage1_lpf.push(s * rot);

        if (++ctx->decim1_count >= 8) { // 2048000 / 8 = 256000 Hz
            ctx->decim1_count = 0;
            Complex dec = ctx->stage1_lpf.compute();
            ctx->process_interm_sample(dec);
        }
    }
    ctx->flush_audio();
}

void radio_demod_get_status(RadioDemodContext *ctx, RadioStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->stereo_locked = ctx->stereo_locked && (ctx->mod == RADIO_MOD_WFM);
    out->signal_dbfs = ctx->sig_dbfs;
    out->channel_dbfs = ctx->ch_dbfs;
    out->snr_db = ctx->snr_db;
    out->pilot_level = ctx->pilot_level_ema;
    out->audio_peak = ctx->audio_peak;
    out->squelch_open = ctx->squelch_open;
    out->modulation = static_cast<int>(ctx->mod);
}

void radio_demod_get_spectrum_span(RadioDemodContext *ctx, float *out_db, int bins, float span_hz) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    float clamped_span = std::clamp(span_hz, 8000.0f, static_cast<float>(INTERM_FS));
    constexpr float HZ_PER_BIN = static_cast<float>(INTERM_FS / SPEC_FFT); // 250 Hz
    float f_min = -0.5f * clamped_span;
    float bin_step = clamped_span / static_cast<float>(bins);
    constexpr int HALF = SPEC_FFT / 2;

    for (int i = 0; i < bins; ++i) {
        float f0 = f_min + static_cast<float>(i) * bin_step;
        float f1 = f0 + bin_step;
        if (bin_step <= HZ_PER_BIN) {
            float f_center = f0 + 0.5f * bin_step;
            float exact = HALF + f_center / HZ_PER_BIN;
            int idx0 = std::clamp(static_cast<int>(std::floor(exact)), 0, SPEC_FFT - 1);
            int idx1 = std::clamp(idx0 + 1, 0, SPEC_FFT - 1);
            float t = std::clamp(exact - static_cast<float>(idx0), 0.0f, 1.0f);
            out_db[i] = ctx->spec_db[static_cast<size_t>(idx0)] * (1.0f - t) +
                        ctx->spec_db[static_cast<size_t>(idx1)] * t;
        } else {
            int b0 = std::clamp(HALF + static_cast<int>(std::lround(f0 / HZ_PER_BIN)), 0, SPEC_FFT - 1);
            int b1 = std::clamp(HALF + static_cast<int>(std::lround(f1 / HZ_PER_BIN)), b0, SPEC_FFT - 1);
            float mx = -120.0f;
            for (int b = b0; b <= b1; ++b) {
                if (ctx->spec_db[static_cast<size_t>(b)] > mx) mx = ctx->spec_db[static_cast<size_t>(b)];
            }
            out_db[i] = mx;
        }
    }
}

void radio_demod_get_spectrum(RadioDemodContext *ctx, float *out_db, int bins) {
    radio_demod_get_spectrum_span(ctx, out_db, bins, static_cast<float>(INTERM_FS));
}

} // extern "C"
