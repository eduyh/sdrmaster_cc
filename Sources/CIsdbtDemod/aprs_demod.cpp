#include "include/aprs_demod.h"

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
constexpr double AUDIO_FS = 48000.0;
constexpr int SPEC_FFT = 256;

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

    void design_bandpass(int taps, double low_hz, double high_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(static_cast<size_t>(taps_), 0.0f);
        hist_.assign(static_cast<size_t>(taps_), T{});
        pos_ = 0;
        double f1 = std::clamp(low_hz / fs, 0.0005, 0.47);
        double f2 = std::clamp(high_hz / fs, f1 + 0.001, 0.48);
        int mid = (taps_ - 1) / 2;
        double center = 0.5 * (f1 + f2);
        double re_sum = 0.0;
        for (int i = 0; i < taps_; ++i) {
            double n = static_cast<double>(i - mid);
            double s2 = (n == 0.0) ? (2.0 * f2) : (std::sin(TWO_PI * f2 * n) / (M_PI * n));
            double s1 = (n == 0.0) ? (2.0 * f1) : (std::sin(TWO_PI * f1 * n) / (M_PI * n));
            double w = 0.42 - 0.5 * std::cos(TWO_PI * i / (taps_ - 1))
                            + 0.08 * std::cos(4.0 * M_PI * i / (taps_ - 1));
            double h = (s2 - s1) * w;
            coeffs_[static_cast<size_t>(i)] = static_cast<float>(h);
            re_sum += h * std::cos(TWO_PI * center * n);
        }
        if (std::abs(re_sum) > 1e-6) {
            for (float &c : coeffs_) c = static_cast<float>(c / re_sum);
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

static uint16_t ax25_crc16(const uint8_t *data, size_t len) {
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

struct HdlcDeframer {
    uint8_t flag_sr = 0;
    bool in_frame = false;
    int ones_count = 0;
    uint8_t cur_byte = 0;
    int bit_in_byte = 0;
    std::vector<uint8_t> frame;

    void reset() {
        flag_sr = 0;
        in_frame = false;
        ones_count = 0;
        cur_byte = 0;
        bit_in_byte = 0;
        frame.clear();
    }

    template <typename EmitFn, typename FailFn>
    void push_bit(int bit, EmitFn &&on_valid, FailFn &&on_crc_fail) {
        flag_sr = static_cast<uint8_t>((flag_sr >> 1) | (bit ? 0x80u : 0x00u));
        if (flag_sr == 0x7Eu) {
            if (in_frame && frame.size() >= 17 && frame.size() <= 332) {
                size_t payload_len = frame.size() - 2;
                uint16_t calc = ax25_crc16(frame.data(), payload_len);
                uint16_t rx = static_cast<uint16_t>(frame[payload_len]) |
                              (static_cast<uint16_t>(frame[payload_len + 1]) << 8);
                if (calc == rx) {
                    on_valid(frame.data(), static_cast<int>(payload_len), calc);
                } else {
                    on_crc_fail();
                }
            }
            frame.clear();
            in_frame = true;
            ones_count = 0;
            cur_byte = 0;
            bit_in_byte = 0;
            return;
        }
        if (!in_frame) return;

        if (bit == 1) {
            ones_count++;
            if (ones_count >= 7) {
                in_frame = false;
                frame.clear();
                ones_count = 0;
                return;
            }
        } else {
            if (ones_count == 5) {
                // Bit unstuffing
                ones_count = 0;
                return;
            }
            if (ones_count == 6) {
                // Part of 0x7E flag handled on next bit
                ones_count = 0;
                return;
            }
            ones_count = 0;
        }

        cur_byte = static_cast<uint8_t>((cur_byte >> 1) | (bit ? 0x80u : 0x00u));
        bit_in_byte++;
        if (bit_in_byte == 8) {
            if (frame.size() < 340) {
                frame.push_back(cur_byte);
            } else {
                in_frame = false;
                frame.clear();
            }
            cur_byte = 0;
            bit_in_byte = 0;
        }
    }
};

struct DedupEntry {
    uint16_t crc = 0;
    int len = 0;
    uint64_t sample_idx = 0;
};

struct Afsk1200Branch {
    float space_gain = 1.0f;
    float prev_m = 0.0f;
    double bit_phase = 0.0;
    int prev_level = 0;
    HdlcDeframer hdlc;

    void reset() {
        prev_m = 0.0f;
        bit_phase = 0.0;
        prev_level = 0;
        hdlc.reset();
    }

    template <typename EmitFn, typename FailFn>
    void feed(float mark_mag, float space_mag, EmitFn &&on_valid, FailFn &&on_crc_fail) {
        float m = mark_mag - space_mag * space_gain;
        if ((m > 0.0f) != (prev_m > 0.0f)) {
            if (bit_phase < 0.5) {
                bit_phase *= 0.72;
            } else {
                bit_phase += (1.0 - bit_phase) * 0.28;
            }
        }
        prev_m = m;

        constexpr double STEP = 1200.0 / AUDIO_FS; // 1 / 40.0
        double prev_phase = bit_phase;
        bit_phase += STEP;
        if (prev_phase < 0.5 && bit_phase >= 0.5) {
            int level = (m > 0.0f) ? 1 : 0;
            int nrzi = (level == prev_level) ? 1 : 0;
            prev_level = level;
            hdlc.push_bit(nrzi, std::forward<EmitFn>(on_valid), std::forward<FailFn>(on_crc_fail));
        }
        if (bit_phase >= 1.0) {
            bit_phase -= 1.0;
        }
    }
};

struct AprsChannel1200 {
    bool enabled = true;
    uint32_t freq_hz = 144660000;
    double if_hz = 240000.0;
    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf;
    FirFilter<Complex> ch_lpf;
    int decim = 0;

    Complex prev_iq{1.0f, 0.0f};
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / AUDIO_FS;
    float prev_fm = 0.0f, cur_fm = 0.0f;
    float dc_ema = 0.0f;
    float audio_agc = 1.0f;

    // 1200 Hz / 2200 Hz Bell 202 quadrature boxcar correlator (40 samples = 1 bit @ 48 kHz)
    static constexpr int BOXCAR_N = 40;
    FirFilter<float> bp_filt;
    double ph_m = 0.0, ph_s = 0.0;
    std::array<float, BOXCAR_N> im_ring{}, qm_ring{}, is_ring{}, qs_ring{};
    float im_sum = 0.0f, qm_sum = 0.0f, is_sum = 0.0f, qs_sum = 0.0f;
    int ring_pos = 0;

    // Twist branches: flat (1.0), +6 dB pre-emphasis boost on 2200 Hz (2.0), -6 dB (0.5)
    std::array<Afsk1200Branch, 3> branches;
    std::array<DedupEntry, 8> dedup{};
    int dedup_pos = 0;
    uint64_t sample_idx = 0;

    float pwr_ema = 1e-6f;
    float rssi_dbfs = -90.0f;
    uint64_t frames_ok = 0;
    uint64_t crc_bad = 0;

    void configure(double in_fs, uint32_t rf_hz, double offset_hz, bool en) {
        freq_hz = rf_hz;
        if_hz = offset_hz;
        enabled = en;
        stage1_lpf.design_lowpass(63, 18000.0, in_fs);
        ch_lpf.design_lowpass(47, 7500.0, INTERM_FS);
        bp_filt.design_bandpass(49, 800.0, 2600.0, AUDIO_FS);
        resample_step = INTERM_FS / AUDIO_FS;
        branches[0].space_gain = 1.0f;
        branches[1].space_gain = 2.0f;
        branches[2].space_gain = 0.5f;
        reset();
    }

    void reset() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        ch_lpf.reset();
        bp_filt.reset();
        decim = 0;
        prev_iq = Complex(1.0f, 0.0f);
        resample_pos = 0.0;
        prev_fm = cur_fm = 0.0f;
        dc_ema = 0.0f;
        audio_agc = 1.0f;
        ph_m = ph_s = 0.0;
        im_ring.fill(0.0f);
        qm_ring.fill(0.0f);
        is_ring.fill(0.0f);
        qs_ring.fill(0.0f);
        im_sum = qm_sum = is_sum = qs_sum = 0.0f;
        ring_pos = 0;
        for (auto &b : branches) b.reset();
        dedup.fill(DedupEntry{});
        dedup_pos = 0;
        sample_idx = 0;
    }

    bool is_duplicate(uint16_t crc, int len) {
        constexpr uint64_t DUP_WINDOW = static_cast<uint64_t>(AUDIO_FS * 0.25); // 250 ms
        for (const auto &d : dedup) {
            if (d.crc == crc && d.len == len && d.sample_idx > 0 && (sample_idx - d.sample_idx) < DUP_WINDOW) {
                return true;
            }
        }
        dedup[static_cast<size_t>(dedup_pos)] = DedupEntry{crc, len, sample_idx};
        dedup_pos = (dedup_pos + 1) % static_cast<int>(dedup.size());
        return false;
    }

    template <typename EmitFn>
    void feed_audio(float x, EmitFn &&on_frame) {
        sample_idx++;
        float bp = bp_filt.process(x);

        constexpr double D_MARK = TWO_PI * 1200.0 / AUDIO_FS;
        constexpr double D_SPACE = TWO_PI * 2200.0 / AUDIO_FS;
        ph_m += D_MARK;
        if (ph_m > M_PI) ph_m -= TWO_PI;
        ph_s += D_SPACE;
        if (ph_s > M_PI) ph_s -= TWO_PI;

        float im = bp * static_cast<float>(std::cos(ph_m));
        float qm = bp * static_cast<float>(std::sin(ph_m));
        float is = bp * static_cast<float>(std::cos(ph_s));
        float qs = bp * static_cast<float>(std::sin(ph_s));

        size_t idx = static_cast<size_t>(ring_pos);
        im_sum += im - im_ring[idx];
        qm_sum += qm - qm_ring[idx];
        is_sum += is - is_ring[idx];
        qs_sum += qs - qs_ring[idx];
        im_ring[idx] = im;
        qm_ring[idx] = qm;
        is_ring[idx] = is;
        qs_ring[idx] = qs;
        ring_pos = (ring_pos + 1) % BOXCAR_N;

        float mark_mag = std::hypot(im_sum, qm_sum);
        float space_mag = std::hypot(is_sum, qs_sum);

        auto on_valid = [&](const uint8_t *data, int len, uint16_t crc) {
            if (!is_duplicate(crc, len)) {
                frames_ok++;
                on_frame(data, len, 1200, freq_hz, rssi_dbfs);
            }
        };
        auto on_fail = [&]() {
            crc_bad++;
        };
        for (auto &b : branches) {
            b.feed(mark_mag, space_mag, on_valid, on_fail);
        }
    }
};

struct AprsChannel9600 {
    bool enabled = true;
    uint32_t freq_hz = 144640000;
    double if_hz = 220000.0;
    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf;
    FirFilter<Complex> ch_lpf;
    FirFilter<float> fm_lpf;
    int decim = 0;

    Complex prev_iq{1.0f, 0.0f};
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / AUDIO_FS;
    float prev_fm = 0.0f, cur_fm = 0.0f;
    float dc_ema = 0.0f;
    float prev_s = 0.0f;
    double bit_phase = 0.0;
    uint32_t lfsr = 0;
    int prev_nrzi_level = 0;
    HdlcDeframer hdlc;

    float pwr_ema = 1e-6f;
    float rssi_dbfs = -90.0f;
    uint64_t frames_ok = 0;
    uint64_t crc_bad = 0;

    void configure(double in_fs, uint32_t rf_hz, double offset_hz, bool en) {
        freq_hz = rf_hz;
        if_hz = offset_hz;
        enabled = en;
        stage1_lpf.design_lowpass(63, 20000.0, in_fs);
        ch_lpf.design_lowpass(47, 9000.0, INTERM_FS);
        fm_lpf.design_lowpass(25, 6500.0, AUDIO_FS);
        resample_step = INTERM_FS / AUDIO_FS;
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
        lfsr = 0;
        prev_nrzi_level = 0;
        hdlc.reset();
    }

    template <typename EmitFn>
    void feed_audio(float raw_fm, EmitFn &&on_frame) {
        float x = fm_lpf.process(raw_fm);
        dc_ema = 0.998f * dc_ema + 0.002f * x;
        float s = x - dc_ema;

        if ((s > 0.0f) != (prev_s > 0.0f)) {
            if (bit_phase < 0.5) {
                bit_phase *= 0.65;
            } else {
                bit_phase += (1.0 - bit_phase) * 0.35;
            }
        }
        prev_s = s;

        constexpr double STEP = 9600.0 / AUDIO_FS; // 0.2 per sample
        double prev_phase = bit_phase;
        bit_phase += STEP;
        if (prev_phase < 0.5 && bit_phase >= 0.5) {
            int raw_bit = (s > 0.0f) ? 1 : 0;
            // G3RUH self-synchronizing descrambler FIRST (x^17 + x^12 + 1)
            int descr = raw_bit ^ static_cast<int>((lfsr >> 11) & 1u) ^ static_cast<int>((lfsr >> 16) & 1u);
            lfsr = ((lfsr << 1) | static_cast<uint32_t>(raw_bit)) & 0x1FFFFu;
            // THEN NRZI decode (polarity invariant)
            int bit = (descr == prev_nrzi_level) ? 1 : 0;
            prev_nrzi_level = descr;

            hdlc.push_bit(
                bit,
                [&](const uint8_t *data, int len, uint16_t) {
                    frames_ok++;
                    on_frame(data, len, 9600, freq_hz, rssi_dbfs);
                },
                [&]() { crc_bad++; }
            );
        }
        if (bit_phase >= 1.0) {
            bit_phase -= 1.0;
        }
    }
};

} // namespace

struct AprsDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    uint32_t center_freq_hz = 144420000;
    AprsChannel1200 ch1200;
    AprsChannel9600 ch9600;

    AprsFrameCallback cb = nullptr;
    void *cb_ud = nullptr;
    AprsAudioCallback audio_cb = nullptr;
    void *audio_ud = nullptr;

    std::array<float, 1024 * 2> audio_buf{};
    int audio_frames = 0;

    // 256-bin RF spectrum centered between active channels
    double spec_nco = 0.0;
    double spec_if_hz = 230000.0;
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

    AprsDemodContext() {
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        configure(2048000.0, 144420000, 144660000, true, 144640000, true);
    }

    ~AprsDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(
        double fs,
        uint32_t center_hz,
        uint32_t f1200_hz,
        bool en1200,
        uint32_t f9600_hz,
        bool en9600
    ) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        center_freq_hz = center_hz;
        double if1200 = static_cast<double>(f1200_hz) - static_cast<double>(center_hz);
        double if9600 = static_cast<double>(f9600_hz) - static_cast<double>(center_hz);
        ch1200.configure(in_fs, f1200_hz, if1200, en1200);
        ch9600.configure(in_fs, f9600_hz, if9600, en9600);
        if (en1200 && en9600) spec_if_hz = 0.5 * (if1200 + if9600);
        else if (en1200) spec_if_hz = if1200;
        else spec_if_hz = if9600;
        spec_lpf.design_lowpass(47, 110000.0, in_fs);
        spec_decim = 0;
        spec_nco = 0.0;
        audio_frames = 0;
    }

    void push_audio(float mono) {
        if (!audio_cb) return;
        float clamped = std::clamp(mono * 0.45f, -0.95f, 0.95f);
        audio_buf[static_cast<size_t>(audio_frames * 2)] = clamped;
        audio_buf[static_cast<size_t>(audio_frames * 2 + 1)] = clamped;
        audio_frames++;
        if (audio_frames >= 1024) {
            audio_cb(audio_buf.data(), audio_frames, audio_ud);
            audio_frames = 0;
        }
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

    template <typename ChT>
    void step_channel(ChT &ch, Complex x, bool emit_audio) {
        if (!ch.enabled) return;
        ch.nco_phase -= TWO_PI * ch.if_hz / in_fs;
        if (ch.nco_phase < -M_PI) ch.nco_phase += TWO_PI;
        if (ch.nco_phase > M_PI) ch.nco_phase -= TWO_PI;
        Complex mixed = x * Complex(static_cast<float>(std::cos(ch.nco_phase)), static_cast<float>(std::sin(ch.nco_phase)));
        ch.stage1_lpf.push(mixed);
        if (++ch.decim < 8) return;
        ch.decim = 0;

        Complex d = ch.stage1_lpf.compute();
        Complex f = ch.ch_lpf.process(d);
        float pwr = std::norm(f);
        ch.pwr_ema = 0.995f * ch.pwr_ema + 0.005f * pwr;
        ch.rssi_dbfs = 10.0f * std::log10(std::max(ch.pwr_ema, 1e-10f));

        Complex prod = f * std::conj(ch.prev_iq);
        ch.prev_iq = f;
        float fm = std::atan2(prod.imag(), prod.real());

        ch.prev_fm = ch.cur_fm;
        ch.cur_fm = fm;
        while (ch.resample_pos < 1.0) {
            float mu = static_cast<float>(ch.resample_pos);
            float s = ch.prev_fm + (ch.cur_fm - ch.prev_fm) * mu;
            ch.feed_audio(s, [&](const uint8_t *bytes, int len, int baud, uint32_t fhz, float rssi) {
                if (cb) cb(bytes, len, baud, fhz, rssi, cb_ud);
            });
            if (emit_audio) {
                push_audio(s);
            }
            ch.resample_pos += ch.resample_step;
        }
        ch.resample_pos -= 1.0;
    }
};

extern "C" {

AprsDemodContext *aprs_demod_create(void) {
    return new AprsDemodContext();
}

void aprs_demod_destroy(AprsDemodContext *ctx) {
    delete ctx;
}

void aprs_demod_reset(AprsDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->ch1200.reset();
    ctx->ch1200.frames_ok = 0;
    ctx->ch1200.crc_bad = 0;
    ctx->ch9600.reset();
    ctx->ch9600.frames_ok = 0;
    ctx->ch9600.crc_bad = 0;
    ctx->spec_db.fill(-90.0f);
    ctx->audio_frames = 0;
}

void aprs_demod_configure(
    AprsDemodContext *ctx,
    double sample_rate_hz,
    uint32_t center_freq_hz,
    uint32_t freq_1200_hz,
    bool enable_1200,
    uint32_t freq_9600_hz,
    bool enable_9600
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, center_freq_hz, freq_1200_hz, enable_1200, freq_9600_hz, enable_9600);
}

void aprs_demod_set_callback(AprsDemodContext *ctx, AprsFrameCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->cb_ud = userdata;
}

void aprs_demod_set_audio_callback(AprsDemodContext *ctx, AprsAudioCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->audio_cb = cb;
    ctx->audio_ud = userdata;
    ctx->audio_frames = 0;
}

void aprs_demod_feed_iq_u8(AprsDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);

    const size_t n_samples = byte_len / 2;
    const double d_spec = -TWO_PI * ctx->spec_if_hz / ctx->in_fs;
    bool primary_is_1200 = ctx->ch1200.enabled;

    for (size_t i = 0; i < n_samples; ++i) {
        float re = (static_cast<float>(iq[2 * i]) - 127.5f) * (1.0f / 127.5f);
        float im = (static_cast<float>(iq[2 * i + 1]) - 127.5f) * (1.0f / 127.5f);
        Complex x(re, im);

        ctx->step_channel(ctx->ch1200, x, primary_is_1200);
        ctx->step_channel(ctx->ch9600, x, !primary_is_1200);

        ctx->spec_nco += d_spec;
        if (ctx->spec_nco < -M_PI) ctx->spec_nco += TWO_PI;
        if (ctx->spec_nco > M_PI) ctx->spec_nco -= TWO_PI;
        Complex sm = x * Complex(static_cast<float>(std::cos(ctx->spec_nco)), static_cast<float>(std::sin(ctx->spec_nco)));
        ctx->spec_lpf.push(sm);
        if (++ctx->spec_decim >= 8) {
            ctx->spec_decim = 0;
            ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = ctx->spec_lpf.compute();
            ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
            if (++ctx->spec_counter >= 64) {
                ctx->spec_counter = 0;
                ctx->update_spectrum();
            }
        }
    }
    if (ctx->audio_cb && ctx->audio_frames > 0) {
        ctx->audio_cb(ctx->audio_buf.data(), ctx->audio_frames, ctx->audio_ud);
        ctx->audio_frames = 0;
    }
}

void aprs_demod_get_status(AprsDemodContext *ctx, AprsStatus *out) {
    if (!ctx || !out) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->frames_1200 = ctx->ch1200.frames_ok;
    out->frames_9600 = ctx->ch9600.frames_ok;
    out->crc_failures = ctx->ch1200.crc_bad + ctx->ch9600.crc_bad;
    if (ctx->ch1200.enabled && ctx->ch9600.enabled) {
        out->signal_dbfs = std::max(ctx->ch1200.rssi_dbfs, ctx->ch9600.rssi_dbfs);
    } else if (ctx->ch1200.enabled) {
        out->signal_dbfs = ctx->ch1200.rssi_dbfs;
    } else {
        out->signal_dbfs = ctx->ch9600.rssi_dbfs;
    }
    out->snr_db = ctx->snr_db;
}

void aprs_demod_get_spectrum(AprsDemodContext *ctx, float *out_db, int bins) {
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
