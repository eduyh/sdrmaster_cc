#include "include/acars_demod.h"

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
constexpr double CH_FS = 32000.0;
constexpr double AUDIO_FS = 24000.0; // 10.0 samples/bit at 2400 bps MSK
constexpr int BIT_SAMPLES = 10;
constexpr int MSK_DELAY = 8;
constexpr int MAX_CHANS = 4;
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

uint16_t acars_crc16(const uint8_t *bytes, size_t len) {
    uint16_t crc = 0;
    for (size_t i = 0; i < len; ++i) {
        crc ^= bytes[i];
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

bool check_odd_parity(uint8_t byte) {
    return (__builtin_popcount(static_cast<unsigned>(byte)) & 1) == 1;
}

struct AcarsChannel {
    uint32_t freq_hz = 131450000;
    double if_hz = 250000.0;
    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf;
    FirFilter<Complex> stage2_lpf;
    FirFilter<float> am_lpf;
    int decim = 0;
    int decim2 = 0;

    double resample_pos = 0.0;
    double resample_step = CH_FS / AUDIO_FS;
    float prev_am = 0.0f, cur_am = 0.0f;
    float dc_prev_in = 0.0f, dc_prev_out = 0.0f;

    // 1800 Hz quadrature MSK demodulator @ 24 kHz (10 samples/bit)
    double msk_phase = 0.0;
    FirFilter<Complex> msk_lpf;
    std::array<Complex, MSK_DELAY> msk_delay{};
    int delay_pos = 0;

    // Bit clock recovery via matched soft-tone transitions
    double bit_phase = 0.0;
    float prev_metric = 0.0f;
    int diff_bit = 1;

    // Frame sync state: 24-bit shift register for SYN SYN SOH / * SYN SOH
    enum class State { WAIT_PRE, IN_MSG };
    struct DecoderBranch {
        State state = State::WAIT_PRE;
        uint32_t sync_sr = 0;
        uint8_t byte_sr = 0;
        int bit_cnt = 0;
        std::vector<uint8_t> raw_bytes;
        uint64_t ok = 0;
        uint64_t crc_bad = 0;

        void reset() {
            state = State::WAIT_PRE;
            sync_sr = 0;
            byte_sr = 0;
            bit_cnt = 0;
            raw_bytes.clear();
        }

        template <typename EmitFn>
        void push_bit(int bit, uint32_t freq, float rssi, EmitFn &&emit) {
            byte_sr = static_cast<uint8_t>((byte_sr >> 1) | (bit ? 0x80u : 0x00u));

            if (state == State::WAIT_PRE) {
                sync_sr = ((sync_sr >> 1) | (bit ? 0x800000u : 0u)) & 0xFFFFFFu;
                // LSB-first odd-parity: SYN=0x16, SOH=0x01, '*'=0x2A
                if (sync_sr == 0x011616u || sync_sr == 0x01162Au) {
                    state = State::IN_MSG;
                    raw_bytes.clear();
                    bit_cnt = 0;
                }
                return;
            }

            if (++bit_cnt < 8) return;
            bit_cnt = 0;

            raw_bytes.push_back(byte_sr);
            // Minimum frame: mode(1)+reg(7)+ack(1)+label(2)+bid(1)+etx(1)+bcs(2) = 15
            if (raw_bytes.size() >= 15) {
                size_t sz = raw_bytes.size();
                uint8_t maybe_end = raw_bytes[sz - 3] & 0x7Fu;
                if (maybe_end == 0x03u || maybe_end == 0x17u) {
                    uint16_t calc = acars_crc16(raw_bytes.data(), sz - 2);
                    uint16_t rx_crc = static_cast<uint16_t>(raw_bytes[sz - 2]) |
                                      (static_cast<uint16_t>(raw_bytes[sz - 1]) << 8);
                    uint16_t full = acars_crc16(raw_bytes.data(), sz);
                    bool crc_ok = (calc == rx_crc || full == 0);

                    if (!crc_ok) {
                        // Parity-guided 1-bit recovery on payload bytes 0 ..< sz-2
                        int bad_idx = -1;
                        int bad_cnt = 0;
                        for (size_t k = 0; k < sz - 2; ++k) {
                            if (!check_odd_parity(raw_bytes[k])) {
                                bad_idx = static_cast<int>(k);
                                bad_cnt++;
                            }
                        }
                        if (bad_cnt == 1 && bad_idx >= 0) {
                            uint8_t orig = raw_bytes[static_cast<size_t>(bad_idx)];
                            for (int b = 0; b < 8; ++b) {
                                raw_bytes[static_cast<size_t>(bad_idx)] = static_cast<uint8_t>(orig ^ (1u << b));
                                uint16_t c2 = acars_crc16(raw_bytes.data(), sz - 2);
                                uint16_t f2 = acars_crc16(raw_bytes.data(), sz);
                                if (c2 == rx_crc || f2 == 0) {
                                    crc_ok = true;
                                    break;
                                }
                            }
                            if (!crc_ok) {
                                raw_bytes[static_cast<size_t>(bad_idx)] = orig;
                            }
                        } else if (bad_cnt == 0) {
                            // 1-bit recovery on the 16-bit BCS (CRC) bytes themselves
                            uint16_t diff_crc = static_cast<uint16_t>(calc ^ rx_crc);
                            if (diff_crc != 0 && (diff_crc & (diff_crc - 1)) == 0) {
                                crc_ok = true;
                            }
                        }
                    }

                    if (crc_ok) {
                        bool parity_all_ok = true;
                        for (size_t k = 0; k < sz - 2; ++k) {
                            if (!check_odd_parity(raw_bytes[k])) {
                                parity_all_ok = false;
                                break;
                            }
                        }
                        if (parity_all_ok) {
                            ok++;
                            std::vector<uint8_t> clean;
                            clean.reserve(sz - 2);
                            for (size_t k = 0; k < sz - 2; ++k) {
                                clean.push_back(raw_bytes[k] & 0x7Fu);
                            }
                            emit(clean.data(), static_cast<int>(clean.size()), freq, rssi);
                            reset();
                            return;
                        }
                    }
                }
            }
            if (raw_bytes.size() > 260) {
                crc_bad++;
                reset();
            }
        }
    };

    DecoderBranch br_nrzi_norm;
    DecoderBranch br_nrzi_inv;
    DecoderBranch br_dir_norm;
    DecoderBranch br_dir_inv;

    float pwr_ema = 1e-6f;
    float rssi_dbfs = -90.0f;

    void configure(double in_fs, uint32_t f_hz, double offset_hz) {
        freq_hz = f_hz;
        if_hz = offset_hz;
        stage1_lpf.design_lowpass(47, 80000.0, in_fs);
        stage2_lpf.design_lowpass(63, 6000.0, INTERM_FS);
        am_lpf.design_lowpass(31, 3800.0, CH_FS);
        msk_lpf.design_lowpass(41, 1100.0, AUDIO_FS);
        resample_step = CH_FS / AUDIO_FS;
        reset();
    }

    void reset() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        stage2_lpf.reset();
        am_lpf.reset();
        msk_lpf.reset();
        msk_delay.fill(Complex(0.0f, 0.0f));
        delay_pos = 0;
        decim = 0;
        decim2 = 0;
        resample_pos = 0.0;
        prev_am = cur_am = 0.0f;
        dc_prev_in = dc_prev_out = 0.0f;
        msk_phase = 0.0;
        bit_phase = 0.0;
        prev_metric = 0.0f;
        diff_bit = 1;
        br_nrzi_norm.reset();
        br_nrzi_inv.reset();
        br_dir_norm.reset();
        br_dir_inv.reset();
    }

    template <typename EmitFn>
    void feed_audio_24k(float x, EmitFn &&emit) {
        // DC block
        float y = x - dc_prev_in + 0.992f * dc_prev_out;
        dc_prev_in = x;
        dc_prev_out = y;

        // Mix down by 1800 Hz (midway between 1200 Hz and 2400 Hz)
        msk_phase += TWO_PI * (-1800.0) / AUDIO_FS;
        if (msk_phase > M_PI) msk_phase -= TWO_PI;
        else if (msk_phase < -M_PI) msk_phase += TWO_PI;
        Complex mixed(y * static_cast<float>(std::cos(msk_phase)),
                      y * static_cast<float>(std::sin(msk_phase)));
        Complex z = msk_lpf.process(mixed);

        Complex old = msk_delay[static_cast<size_t>(delay_pos)];
        msk_delay[static_cast<size_t>(delay_pos)] = z;
        if (++delay_pos >= MSK_DELAY) delay_pos = 0;

        // Phase rotation over symbol period: + for 2400 Hz, - for 1200 Hz.
        // Normalize by magnitude so 2400 Hz voice-band rolloff does not skew zero-crossings.
        Complex diff = z * std::conj(old);
        float dmag = std::abs(diff);
        float metric = (dmag > 1e-6f) ? (diff.imag() / dmag) : 0.0f;

        bool any_in_msg = (br_nrzi_norm.state == State::IN_MSG ||
                           br_nrzi_inv.state == State::IN_MSG ||
                           br_dir_norm.state == State::IN_MSG ||
                           br_dir_inv.state == State::IN_MSG);
        double alpha = any_in_msg ? 0.08 : 0.40;

        // Zero-crossing bit clock alignment (10 samples/bit)
        if ((prev_metric <= 0.0f && metric > 0.0f) || (prev_metric >= 0.0f && metric < 0.0f)) {
            if (bit_phase < 0.5) bit_phase *= (1.0 - alpha);
            else bit_phase += (1.0 - bit_phase) * alpha;
        }
        prev_metric = metric;

        double prev_bp = bit_phase;
        bit_phase += 1.0 / static_cast<double>(BIT_SAMPLES);
        if (prev_bp < 0.5 && bit_phase >= 0.5) {
            int tone = (metric >= 0.0f) ? 1 : 0; // 1 = 2400 Hz (same bit), 0 = 1200 Hz (bit flip)
            if (tone == 0) diff_bit ^= 1;
            br_nrzi_norm.push_bit(diff_bit, freq_hz, rssi_dbfs, emit);
            br_nrzi_inv.push_bit(1 - diff_bit, freq_hz, rssi_dbfs, emit);
            br_dir_norm.push_bit(tone, freq_hz, rssi_dbfs, emit);
            br_dir_inv.push_bit(1 - tone, freq_hz, rssi_dbfs, emit);
        }
        if (bit_phase >= 1.0) {
            bit_phase -= 1.0;
        }
    }
};

} // namespace

struct AcarsDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    uint32_t center_freq_hz = 131200000;
    int num_chans = 0;
    std::array<AcarsChannel, MAX_CHANS> chans{};
    AcarsFrameCallback cb = nullptr;
    void *ud = nullptr;

    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    int spec_pos = 0;
    int spec_counter = 0;
    double spec_nco = 0.0;
    double spec_if_hz = 250000.0;
    FirFilter<Complex> spec_lpf;
    int spec_decim = 0;
    float snr_db = 0.0f;

    AcarsDemodContext() {
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        uint32_t defaults[4] = {131250000, 131450000, 131550000, 131725000};
        configure(2048000.0, 131200000, defaults, 4);
    }

    ~AcarsDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(double fs, uint32_t center_hz, const uint32_t *freqs, int n) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        center_freq_hz = center_hz;
        num_chans = std::clamp(n, 0, MAX_CHANS);
        for (int i = 0; i < num_chans; ++i) {
            double off = static_cast<double>(freqs[i]) - static_cast<double>(center_hz);
            chans[static_cast<size_t>(i)].configure(in_fs, freqs[i], off);
        }
        spec_lpf.design_lowpass(47, 110000.0, in_fs);
        if (num_chans >= 3) {
            double mid = 0.5 * (static_cast<double>(freqs[1]) + static_cast<double>(freqs[2]));
            spec_if_hz = mid - static_cast<double>(center_hz);
        } else if (num_chans >= 1) {
            spec_if_hz = static_cast<double>(freqs[0]) - static_cast<double>(center_hz);
        } else {
            spec_if_hz = 250000.0;
        }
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
        float noise = 0.0f, peak = -120.0f;
        for (int i = 0; i < SPEC_FFT; ++i) {
            int src = (i + HALF) & (SPEC_FFT - 1);
            float p = (fft_re[static_cast<size_t>(src)] * fft_re[static_cast<size_t>(src)] +
                       fft_im[static_cast<size_t>(src)] * fft_im[static_cast<size_t>(src)]) / (SPEC_FFT * SPEC_FFT);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.72f * spec_db[static_cast<size_t>(i)] + 0.28f * db;
            if (spec_db[static_cast<size_t>(i)] > peak) peak = spec_db[static_cast<size_t>(i)];
            if (i < 48 || i >= SPEC_FFT - 48) noise += spec_db[static_cast<size_t>(i)];
        }
        snr_db = std::max(0.0f, peak - noise / 96.0f);
    }
};

extern "C" {

AcarsDemodContext *acars_demod_create(void) {
    return new AcarsDemodContext();
}

void acars_demod_destroy(AcarsDemodContext *ctx) {
    delete ctx;
}

void acars_demod_reset(AcarsDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (int i = 0; i < ctx->num_chans; ++i) {
        ctx->chans[static_cast<size_t>(i)].reset();
        ctx->chans[static_cast<size_t>(i)].br_nrzi_norm.ok = 0;
        ctx->chans[static_cast<size_t>(i)].br_nrzi_inv.ok = 0;
        ctx->chans[static_cast<size_t>(i)].br_dir_norm.ok = 0;
        ctx->chans[static_cast<size_t>(i)].br_dir_inv.ok = 0;
        ctx->chans[static_cast<size_t>(i)].br_nrzi_norm.crc_bad = 0;
        ctx->chans[static_cast<size_t>(i)].br_nrzi_inv.crc_bad = 0;
        ctx->chans[static_cast<size_t>(i)].br_dir_norm.crc_bad = 0;
        ctx->chans[static_cast<size_t>(i)].br_dir_inv.crc_bad = 0;
    }
}

void acars_demod_configure(
    AcarsDemodContext *ctx,
    double sample_rate_hz,
    uint32_t center_freq_hz,
    const uint32_t *chan_freqs_hz,
    int num_chans
) {
    if (!ctx || !chan_freqs_hz) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, center_freq_hz, chan_freqs_hz, num_chans);
}

void acars_demod_set_callback(AcarsDemodContext *ctx, AcarsFrameCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void acars_demod_feed_iq_u8(AcarsDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n = byte_len / 2;
    constexpr float SCALE = 1.0f / 127.5f;
    const double spec_step = TWO_PI * (-ctx->spec_if_hz) / ctx->in_fs;

    auto emit = [ctx](const uint8_t *bytes, int len, uint32_t freq, float rssi) {
        if (ctx->cb) ctx->cb(bytes, len, freq, rssi, ctx->ud);
    };

    for (size_t i = 0; i < n; ++i) {
        Complex s((static_cast<float>(iq[2 * i]) - 127.5f) * SCALE,
                  (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE);

        for (int c = 0; c < ctx->num_chans; ++c) {
            AcarsChannel &ch = ctx->chans[static_cast<size_t>(c)];
            ch.nco_phase += TWO_PI * (-ch.if_hz) / ctx->in_fs;
            if (ch.nco_phase > M_PI) ch.nco_phase -= TWO_PI;
            else if (ch.nco_phase < -M_PI) ch.nco_phase += TWO_PI;
            Complex rot(static_cast<float>(std::cos(ch.nco_phase)), static_cast<float>(std::sin(ch.nco_phase)));
            ch.stage1_lpf.push(s * rot);
            if (++ch.decim >= 8) {
                ch.decim = 0;
                Complex dec1 = ch.stage1_lpf.compute();
                ch.stage2_lpf.push(dec1);
                if (++ch.decim2 >= 8) {
                    ch.decim2 = 0;
                    Complex dec2 = ch.stage2_lpf.compute();
                    float pwr = std::norm(dec2);
                    ch.pwr_ema += 0.01f * (pwr - ch.pwr_ema);
                    ch.rssi_dbfs = 10.0f * std::log10(std::max(ch.pwr_ema, 1e-10f));
                    float env = ch.am_lpf.process(std::abs(dec2));
                    ch.prev_am = ch.cur_am;
                    ch.cur_am = env;
                    while (ch.resample_pos < 1.0) {
                        float mu = static_cast<float>(ch.resample_pos);
                        float a = ch.prev_am + mu * (ch.cur_am - ch.prev_am);
                        ch.feed_audio_24k(a, emit);
                        ch.resample_pos += ch.resample_step;
                    }
                    ch.resample_pos -= 1.0;
                }
            }
        }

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

void acars_demod_feed_audio_24k(AcarsDemodContext *ctx, int chan_idx, const float *samples, int count) {
    if (!ctx || !samples || count <= 0 || chan_idx < 0 || chan_idx >= ctx->num_chans) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    AcarsChannel &ch = ctx->chans[static_cast<size_t>(chan_idx)];
    auto emit = [ctx](const uint8_t *bytes, int len, uint32_t freq, float rssi) {
        if (ctx->cb) ctx->cb(bytes, len, freq, rssi, ctx->ud);
    };
    for (int i = 0; i < count; ++i) {
        ch.feed_audio_24k(samples[i], emit);
    }
}

void acars_demod_get_status(AcarsDemodContext *ctx, AcarsStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->num_channels = ctx->num_chans;
    float best = -90.0f;
    for (int i = 0; i < ctx->num_chans; ++i) {
        const auto &c = ctx->chans[static_cast<size_t>(i)];
        uint64_t ch_ok = c.br_nrzi_norm.ok + c.br_nrzi_inv.ok + c.br_dir_norm.ok + c.br_dir_inv.ok;
        uint64_t ch_bad = c.br_nrzi_norm.crc_bad + c.br_nrzi_inv.crc_bad + c.br_dir_norm.crc_bad + c.br_dir_inv.crc_bad;
        out->messages_ok += ch_ok;
        out->crc_failures += ch_bad;
        if (i < 4) {
            out->chan_ok[i] = ch_ok;
            out->chan_crc_bad[i] = ch_bad;
        }
        if (c.rssi_dbfs > best) best = c.rssi_dbfs;
    }
    out->signal_dbfs = best;
    out->snr_db = ctx->snr_db;
}

void acars_demod_get_spectrum(AcarsDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int n = std::min(bins, SPEC_FFT);
    std::memcpy(out_db, ctx->spec_db.data(), static_cast<size_t>(n) * sizeof(float));
}

} // extern "C"
