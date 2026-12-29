#include "include/ais_demod.h"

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
constexpr double SYMBOL_FS = 48000.0; // 5.0 samples per 9600 bps bit
constexpr double BIT_RATE = 9600.0;
constexpr int SPEC_FFT = 256;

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

uint16_t ais_crc16(const uint8_t *data, size_t len) {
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
    return crc;
}

struct AisChannel {
    int id = 0;
    double if_hz = 0.0;
    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf;
    FirFilter<Complex> ch_lpf;
    FirFilter<float> fm_lpf;
    int decim = 0;

    Complex prev_iq{1.0f, 0.0f};
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / SYMBOL_FS;
    float prev_fm = 0.0f, cur_fm = 0.0f;
    float dc_ema = 0.0f;
    float prev_s = 0.0f;

    // 9600 bps bit clock (5.0 samples/bit at 48 kHz)
    double bit_phase = 0.0;
    int prev_level = 0;

    // HDLC state
    uint8_t flag_sr = 0;
    bool in_frame = false;
    int ones_count = 0;
    uint8_t cur_byte = 0;
    int bit_in_byte = 0;
    std::vector<uint8_t> frame;

    float ch_pwr_ema = 1e-6f;
    float rssi_dbfs = -90.0f;
    uint64_t frames_ok = 0;
    uint64_t crc_bad = 0;

    void configure(int chan_id, double in_fs, double offset_hz) {
        id = chan_id;
        if_hz = offset_hz;
        stage1_lpf.design_lowpass(63, 18000.0, in_fs);
        ch_lpf.design_lowpass(47, 11000.0, INTERM_FS);
        fm_lpf.design_lowpass(25, 7200.0, SYMBOL_FS);
        resample_step = INTERM_FS / SYMBOL_FS;
        reset();
    }

    void reset() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        ch_lpf.reset();
        fm_lpf.reset();
        decim = 0;
        prev_iq = Complex(1.0f, 0.0f);
        resample_pos = 0.0;
        prev_fm = cur_fm = 0.0f;
        dc_ema = 0.0f;
        prev_s = 0.0f;
        bit_phase = 0.0;
        prev_level = 0;
        flag_sr = 0;
        in_frame = false;
        ones_count = 0;
        cur_byte = 0;
        bit_in_byte = 0;
        frame.clear();
    }

    template <typename EmitFn>
    void handle_nrzi_bit(int bit, EmitFn &&emit) {
        flag_sr = static_cast<uint8_t>((flag_sr >> 1) | (bit ? 0x80u : 0x00u));
        if (flag_sr == 0x7Eu) {
            if (in_frame && frame.size() >= 10) {
                uint16_t check = ais_crc16(frame.data(), frame.size());
                if (check == 0xF0B8u) {
                    frames_ok++;
                    emit(frame.data(), static_cast<int>(frame.size() - 2), id, rssi_dbfs);
                } else {
                    crc_bad++;
                }
            }
            in_frame = true;
            ones_count = 0;
            cur_byte = 0;
            bit_in_byte = 0;
            frame.clear();
            return;
        }

        if (!in_frame) return;

        if (bit == 1) {
            ones_count++;
            if (ones_count >= 7) {
                // Abort sequence
                in_frame = false;
                frame.clear();
                return;
            }
        } else {
            if (ones_count == 5) {
                // Stuffed zero bit — skip
                ones_count = 0;
                return;
            }
            ones_count = 0;
        }

        cur_byte = static_cast<uint8_t>((cur_byte >> 1) | (bit ? 0x80u : 0x00u));
        if (++bit_in_byte == 8) {
            bit_in_byte = 0;
            if (frame.size() < 128) {
                frame.push_back(cur_byte);
            } else {
                in_frame = false;
                frame.clear();
            }
        }
    }

    template <typename EmitFn>
    void feed_48k_fm(float raw_fm, EmitFn &&emit) {
        float flt = fm_lpf.process(raw_fm);
        dc_ema += 0.002f * (flt - dc_ema);
        float s = flt - dc_ema;

        // Zero-crossing bit clock alignment
        if ((prev_s <= 0.0f && s > 0.0f) || (prev_s >= 0.0f && s < 0.0f)) {
            if (bit_phase < 0.5) {
                bit_phase *= 0.65;
            } else {
                bit_phase = bit_phase + (1.0 - bit_phase) * 0.35;
            }
        }
        prev_s = s;

        bit_phase += BIT_RATE / SYMBOL_FS; // 0.2 per sample
        if (bit_phase >= 0.5 && (bit_phase - BIT_RATE / SYMBOL_FS) < 0.5) {
            int level = (s > 0.0f) ? 1 : 0;
            int nrzi_bit = (level == prev_level) ? 1 : 0;
            prev_level = level;
            handle_nrzi_bit(nrzi_bit, std::forward<EmitFn>(emit));
        }
        if (bit_phase >= 1.0) {
            bit_phase -= 1.0;
        }
    }
};

} // namespace

struct AisDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    AisChannel ch_a;
    AisChannel ch_b;
    AisFrameCallback cb = nullptr;
    void *ud = nullptr;

    // Spectrum centered midway between A and B
    double spec_nco = 0.0;
    double spec_if_hz = 250000.0;
    FirFilter<Complex> spec_lpf;
    int spec_decim = 0;
    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    int spec_pos = 0;
    int spec_counter = 0;
    float snr_db = 0.0f;

    AisDemodContext() {
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        configure(2048000.0, 225000.0, 275000.0);
    }

    ~AisDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(double fs, double if_a, double if_b) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        ch_a.configure(0, in_fs, if_a);
        ch_b.configure(1, in_fs, if_b);
        spec_if_hz = 0.5 * (if_a + if_b);
        spec_lpf.design_lowpass(47, 110000.0, in_fs);
        spec_decim = 0;
        spec_nco = 0.0;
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

    void process_channel(AisChannel &ch, Complex s) {
        double step = TWO_PI * (-ch.if_hz) / in_fs;
        ch.nco_phase += step;
        if (ch.nco_phase > M_PI) ch.nco_phase -= TWO_PI;
        else if (ch.nco_phase < -M_PI) ch.nco_phase += TWO_PI;
        Complex rot(static_cast<float>(std::cos(ch.nco_phase)), static_cast<float>(std::sin(ch.nco_phase)));
        ch.stage1_lpf.push(s * rot);
        if (++ch.decim >= 8) {
            ch.decim = 0;
            Complex dec = ch.ch_lpf.process(ch.stage1_lpf.compute());
            float pwr = std::norm(dec);
            ch.ch_pwr_ema += 0.004f * (pwr - ch.ch_pwr_ema);
            ch.rssi_dbfs = 10.0f * std::log10(std::max(ch.ch_pwr_ema, 1e-10f));

            Complex prod = dec * std::conj(ch.prev_iq);
            ch.prev_iq = dec;
            float angle = std::atan2(prod.imag(), prod.real());

            ch.prev_fm = ch.cur_fm;
            ch.cur_fm = angle;
            while (ch.resample_pos < 1.0) {
                float mu = static_cast<float>(ch.resample_pos);
                float fm = ch.prev_fm + mu * (ch.cur_fm - ch.prev_fm);
                ch.feed_48k_fm(fm, [this](const uint8_t *payload, int len, int chan, float rssi) {
                    if (cb) cb(payload, len, chan, rssi, ud);
                });
                ch.resample_pos += ch.resample_step;
            }
            ch.resample_pos -= 1.0;
        }
    }
};

extern "C" {

AisDemodContext *ais_demod_create(void) {
    return new AisDemodContext();
}

void ais_demod_destroy(AisDemodContext *ctx) {
    delete ctx;
}

void ais_demod_reset(AisDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->ch_a.reset();
    ctx->ch_b.reset();
    ctx->ch_a.frames_ok = ctx->ch_a.crc_bad = 0;
    ctx->ch_b.frames_ok = ctx->ch_b.crc_bad = 0;
}

void ais_demod_configure(AisDemodContext *ctx, double sample_rate_hz, double if_ch_a_hz, double if_ch_b_hz) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, if_ch_a_hz, if_ch_b_hz);
}

void ais_demod_set_callback(AisDemodContext *ctx, AisFrameCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void ais_demod_feed_iq_u8(AisDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n = byte_len / 2;
    constexpr float SCALE = 1.0f / 127.5f;
    const double spec_step = TWO_PI * (-ctx->spec_if_hz) / ctx->in_fs;

    for (size_t i = 0; i < n; ++i) {
        Complex s((static_cast<float>(iq[2 * i]) - 127.5f) * SCALE,
                  (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE);
        ctx->process_channel(ctx->ch_a, s);
        ctx->process_channel(ctx->ch_b, s);

        ctx->spec_nco += spec_step;
        if (ctx->spec_nco > M_PI) ctx->spec_nco -= TWO_PI;
        else if (ctx->spec_nco < -M_PI) ctx->spec_nco += TWO_PI;
        Complex srot(static_cast<float>(std::cos(ctx->spec_nco)), static_cast<float>(std::sin(ctx->spec_nco)));
        ctx->spec_lpf.push(s * srot);
        if (++ctx->spec_decim >= 8) {
            ctx->spec_decim = 0;
            ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = ctx->spec_lpf.compute();
            ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
            if (++ctx->spec_counter >= 10240) {
                ctx->spec_counter = 0;
                ctx->update_spectrum();
            }
        }
    }
}

void ais_demod_get_status(AisDemodContext *ctx, AisStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->frames_a = ctx->ch_a.frames_ok;
    out->frames_b = ctx->ch_b.frames_ok;
    out->crc_failures = ctx->ch_a.crc_bad + ctx->ch_b.crc_bad;
    out->signal_dbfs = std::max(ctx->ch_a.rssi_dbfs, ctx->ch_b.rssi_dbfs);
    out->snr_db = ctx->snr_db;
}

void ais_demod_get_spectrum(AisDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int n = std::min(bins, SPEC_FFT);
    std::memcpy(out_db, ctx->spec_db.data(), static_cast<size_t>(n) * sizeof(float));
}

} // extern "C"
