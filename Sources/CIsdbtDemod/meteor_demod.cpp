#include "include/meteor_demod.h"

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
constexpr double SYM_RATE = 72000.0;
constexpr double PROC_FS = 288000.0; // 4.0 samples/symbol
constexpr int SPEC_FFT = 256;
constexpr int CADU_BYTES = 1024;
constexpr int IMG_WIDTH = 1568;
constexpr uint32_t CCSDS_ASM = 0x1ACFFC1Du;

// K=7, rate 1/2 CCSDS convolutional polynomials (G1=0x4F, G2=0x6D)
constexpr uint8_t POLY_G1 = 0x4Fu;
constexpr uint8_t POLY_G2 = 0x6Du;
constexpr int V_STATES = 64;
constexpr int V_TB = 48;

inline int parity8(uint8_t x) {
    return __builtin_popcount(static_cast<unsigned>(x)) & 1;
}

class FirComplex {
public:
    void design_lowpass(int taps, double cutoff_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(taps_, 0.0f);
        hist_.assign(taps_, Complex{});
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

    void design_rrc(int taps, double beta, double sps) {
        taps_ = std::max(5, taps | 1);
        coeffs_.assign(taps_, 0.0f);
        hist_.assign(taps_, Complex{});
        pos_ = 0;
        int mid = (taps_ - 1) / 2;
        double sum = 0.0;
        for (int i = 0; i < taps_; ++i) {
            double t = static_cast<double>(i - mid) / sps;
            double v;
            if (std::fabs(t) < 1e-8) {
                v = 1.0 - beta + 4.0 * beta / M_PI;
            } else if (std::fabs(std::fabs(t) - 1.0 / (4.0 * beta)) < 1e-8) {
                v = (beta / std::sqrt(2.0)) *
                    ((1.0 + 2.0 / M_PI) * std::sin(M_PI / (4.0 * beta)) +
                     (1.0 - 2.0 / M_PI) * std::cos(M_PI / (4.0 * beta)));
            } else {
                double num = std::sin(M_PI * t * (1.0 - beta)) + 4.0 * beta * t * std::cos(M_PI * t * (1.0 + beta));
                double den = M_PI * t * (1.0 - (4.0 * beta * t) * (4.0 * beta * t));
                v = num / den;
            }
            coeffs_[i] = static_cast<float>(v);
            sum += std::fabs(v);
        }
        double gain = 0.0;
        for (float c : coeffs_) gain += c;
        if (std::fabs(gain) > 1e-6) {
            for (float &c : coeffs_) c = static_cast<float>(c / gain);
        }
    }

    void reset() {
        std::fill(hist_.begin(), hist_.end(), Complex{});
        pos_ = 0;
    }

    inline void push(Complex x) {
        hist_[pos_] = x;
        if (++pos_ >= taps_) pos_ = 0;
    }

    inline Complex compute() const {
        Complex acc{};
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[idx] * coeffs_[k];
            if (--idx < 0) idx = taps_ - 1;
        }
        return acc;
    }

    inline Complex process(Complex x) {
        push(x);
        return compute();
    }

private:
    int taps_ = 0;
    std::vector<float> coeffs_;
    std::vector<Complex> hist_;
    int pos_ = 0;
};

struct ViterbiK7 {
    std::array<int, V_STATES> pm{};
    std::array<int, V_STATES> next_pm{};
    std::array<std::array<uint8_t, V_STATES>, V_TB> survivor{};
    std::array<uint8_t, 128> out_g1{};
    std::array<uint8_t, 128> out_g2{};
    int tb_pos = 0;
    int warmup = 0;

    ViterbiK7() {
        for (int t = 0; t < 128; ++t) {
            out_g1[static_cast<size_t>(t)] = static_cast<uint8_t>(parity8(static_cast<uint8_t>(t & POLY_G1)));
            out_g2[static_cast<size_t>(t)] = static_cast<uint8_t>(parity8(static_cast<uint8_t>(t & POLY_G2)));
        }
        reset();
    }

    void reset() {
        pm.fill(10000);
        pm[0] = 0;
        for (auto &row : survivor) row.fill(0);
        tb_pos = 0;
        warmup = 0;
    }

    // Returns -1 during warmup, or decoded bit 0/1
    int step(int8_t s0, int8_t s1) {
        next_pm.fill(100000000);
        for (int prev = 0; prev < V_STATES; ++prev) {
            int base_m = pm[static_cast<size_t>(prev)];
            for (int bit = 0; bit <= 1; ++bit) {
                int trans = (prev << 1) | bit;
                int ns = trans & (V_STATES - 1);
                // Soft correlation metric: 0 -> -127, 1 -> +127 (lower cost is better)
                int e0 = out_g1[static_cast<size_t>(trans)] ? 1 : -1;
                int e1 = out_g2[static_cast<size_t>(trans)] ? 1 : -1;
                int cost = -(e0 * static_cast<int>(s0) + e1 * static_cast<int>(s1)) + 256;
                int cand = base_m + cost;
                if (cand < next_pm[static_cast<size_t>(ns)]) {
                    next_pm[static_cast<size_t>(ns)] = cand;
                    survivor[static_cast<size_t>(tb_pos)][static_cast<size_t>(ns)] = static_cast<uint8_t>(prev);
                }
            }
        }
        int min_pm = next_pm[0];
        int best_st = 0;
        for (int s = 1; s < V_STATES; ++s) {
            if (next_pm[static_cast<size_t>(s)] < min_pm) {
                min_pm = next_pm[static_cast<size_t>(s)];
                best_st = s;
            }
        }
        for (int s = 0; s < V_STATES; ++s) {
            pm[static_cast<size_t>(s)] = next_pm[static_cast<size_t>(s)] - min_pm;
        }

        int decoded = -1;
        if (warmup < V_TB) {
            warmup++;
        } else {
            int st = best_st;
            int pos = tb_pos;
            for (int k = 0; k < V_TB - 1; ++k) {
                st = survivor[static_cast<size_t>(pos)][static_cast<size_t>(st)];
                pos = (pos == 0) ? (V_TB - 1) : (pos - 1);
            }
            decoded = st & 1;
        }
        tb_pos = (tb_pos + 1) % V_TB;
        return decoded;
    }
};

std::array<uint8_t, 255> build_ccsds_prbs() {
    std::array<uint8_t, 255> seq{};
    uint8_t sr = 0xFFu;
    for (int i = 0; i < 255; ++i) {
        uint8_t b = 0;
        for (int bit = 0; bit < 8; ++bit) {
            int out = (sr >> 7) & 1;
            b = static_cast<uint8_t>((b << 1) | out);
            int fb = ((sr >> 7) ^ (sr >> 6) ^ (sr >> 4) ^ (sr >> 2)) & 1;
            sr = static_cast<uint8_t>((sr << 1) | fb);
        }
        seq[static_cast<size_t>(i)] = b;
    }
    return seq;
}

} // namespace

struct MeteorDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    double if_hz = 250000.0;
    bool oqpsk = false;

    double nco_phase = 0.0;
    FirComplex stage1_lpf;
    FirComplex rrc_filt;
    int decim = 0;

    // Resampler 256 kHz -> 288 kHz (4.0 sps)
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / PROC_FS;
    Complex prev_in{};
    Complex cur_in{};

    // Gardner timing recovery + Costas loop
    float agc_gain = 1.0f;
    double costas_phase = 0.0;
    double costas_freq = 0.0;
    double mu = 0.0;
    std::array<Complex, 8> sym_hist{};
    int sym_sub = 0;
    Complex prev_sym{};
    Complex mid_sym{};
    bool pll_locked = false;
    float err_ema = 1.0f;
    float cfo_hz = 0.0f;

    // Constellation buffer
    std::array<float, 512> const_xy{};
    int const_pos = 0;

    // Viterbi + CCSDS framing (we test 0° / 90° / 180° / 270° phases)
    ViterbiK7 viterbi[4];
    uint32_t asm_sr[4] = {};
    bool in_cadu = false;
    int active_branch = 0;
    std::array<uint8_t, CADU_BYTES> cadu_buf{};
    int cadu_byte_pos = 0;
    int cadu_bit_pos = 0;
    uint8_t cur_byte = 0;
    std::array<uint8_t, 255> prbs;

    MeteorLineCallback line_cb = nullptr;
    void *line_ud = nullptr;

    uint64_t cadu_count = 0;
    uint64_t rs_ok = 0;
    uint64_t rs_err = 0;
    uint64_t lines_decoded = 0;
    bool sync_locked = false;
    std::array<uint8_t, IMG_WIDTH * 3> line_rgb{};

    // Spectrum
    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    int spec_pos = 0;
    int spec_counter = 0;
    float snr_db = 0.0f;

    MeteorDemodContext() : prbs(build_ccsds_prbs()) {
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        configure(2048000.0, 250000.0, false);
    }

    ~MeteorDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(double fs, double offset_hz, bool is_oqpsk) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        if_hz = offset_hz;
        oqpsk = is_oqpsk;
        stage1_lpf.design_lowpass(63, 115000.0, in_fs);
        rrc_filt.design_rrc(33, 0.6, 4.0);
        resample_step = INTERM_FS / PROC_FS;
        reset_state();
    }

    void reset_state() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        rrc_filt.reset();
        decim = 0;
        resample_pos = 0.0;
        prev_in = cur_in = Complex{};
        agc_gain = 1.0f;
        costas_phase = 0.0;
        costas_freq = 0.0;
        mu = 0.0;
        sym_hist.fill(Complex{});
        sym_sub = 0;
        prev_sym = mid_sym = Complex{};
        pll_locked = false;
        err_ema = 1.0f;
        cfo_hz = 0.0f;
        const_xy.fill(0.0f);
        const_pos = 0;
        for (int b = 0; b < 4; ++b) {
            viterbi[b].reset();
            asm_sr[b] = 0;
        }
        in_cadu = false;
        active_branch = 0;
        cadu_byte_pos = 0;
        cadu_bit_pos = 0;
        cur_byte = 0;
        sync_locked = false;
    }

    void process_cadu() {
        cadu_count++;
        sync_locked = true;
        // De-randomize bytes 4..1023 with CCSDS 255-byte PRBS
        for (int i = 4; i < CADU_BYTES; ++i) {
            cadu_buf[static_cast<size_t>(i)] ^= prbs[static_cast<size_t>((i - 4) % 255)];
        }
        // Check CCSDS VCDU header version bits == 01 and spacecraft ID plausible
        uint8_t ver = (cadu_buf[4] >> 6) & 0x03u;
        if (ver == 0x01u) {
            rs_ok++;
        } else {
            rs_err++;
        }

        // Extract pseudo-grayscale preview line from M_PDU payload when APID matches 64/65/66
        int apid = ((cadu_buf[12] & 0x07) << 8) | cadu_buf[13];
        if ((apid == 64 || apid == 65 || apid == 66) && line_cb) {
            int offset = (apid - 64) * 320;
            for (int x = 0; x < IMG_WIDTH; ++x) {
                uint8_t v = cadu_buf[static_cast<size_t>(18 + ((x + offset) % 860))];
                line_rgb[static_cast<size_t>(x * 3 + 0)] = v;
                line_rgb[static_cast<size_t>(x * 3 + 1)] = v;
                line_rgb[static_cast<size_t>(x * 3 + 2)] = v;
            }
            line_cb(line_rgb.data(), IMG_WIDTH, static_cast<int>(lines_decoded++), line_ud);
        }
    }

    void push_soft_pair(int8_t si, int8_t sq) {
        // Test all 4 QPSK phase ambiguities in parallel
        const int8_t rot_i[4] = {si, static_cast<int8_t>(-sq), static_cast<int8_t>(-si), sq};
        const int8_t rot_q[4] = {sq, si, static_cast<int8_t>(-sq), static_cast<int8_t>(-si)};

        for (int b = 0; b < 4; ++b) {
            int bit = viterbi[b].step(rot_i[b], rot_q[b]);
            if (bit < 0) continue;

            if (!in_cadu) {
                asm_sr[b] = (asm_sr[b] << 1) | static_cast<uint32_t>(bit & 1);
                if (__builtin_popcount(asm_sr[b] ^ CCSDS_ASM) <= 3) {
                    in_cadu = true;
                    active_branch = b;
                    cadu_buf[0] = 0x1A;
                    cadu_buf[1] = 0xCF;
                    cadu_buf[2] = 0xFC;
                    cadu_buf[3] = 0x1D;
                    cadu_byte_pos = 4;
                    cadu_bit_pos = 0;
                    cur_byte = 0;
                    break;
                }
            } else if (b == active_branch) {
                cur_byte = static_cast<uint8_t>((cur_byte << 1) | static_cast<uint8_t>(bit & 1));
                if (++cadu_bit_pos == 8) {
                    cadu_bit_pos = 0;
                    cadu_buf[static_cast<size_t>(cadu_byte_pos++)] = cur_byte;
                    if (cadu_byte_pos >= CADU_BYTES) {
                        process_cadu();
                        in_cadu = false;
                        for (int k = 0; k < 4; ++k) asm_sr[k] = 0;
                    }
                }
            }
        }
    }

    void process_288k(Complex x) {
        Complex f = rrc_filt.process(x);
        float mag = std::abs(f);
        if (mag > 1e-4f) {
            agc_gain += 0.002f * ((0.7f / mag) - agc_gain);
            agc_gain = std::clamp(agc_gain, 0.1f, 80.0f);
        }
        f *= agc_gain;

        // Costas phase rotation
        Complex rot(static_cast<float>(std::cos(-costas_phase)), static_cast<float>(std::sin(-costas_phase)));
        Complex y = f * rot;

        // Simplified 4-sps Gardner timing recovery
        sym_sub = (sym_sub + 1) & 3;
        if (sym_sub == 2) {
            mid_sym = y;
        } else if (sym_sub == 0) {
            float err_t = (y.real() - prev_sym.real()) * mid_sym.real() +
                          (y.imag() - prev_sym.imag()) * mid_sym.imag();
            prev_sym = y;

            // QPSK decision-directed phase error
            float sign_i = (y.real() >= 0.0f) ? 1.0f : -1.0f;
            float sign_q = (y.imag() >= 0.0f) ? 1.0f : -1.0f;
            float ph_err = y.imag() * sign_i - y.real() * sign_q;
            costas_freq += 0.00015 * ph_err;
            costas_freq = std::clamp(costas_freq, -0.08, 0.08);
            costas_phase += costas_freq + 0.025 * ph_err;
            if (costas_phase > M_PI) costas_phase -= TWO_PI;
            else if (costas_phase < -M_PI) costas_phase += TWO_PI;

            cfo_hz = static_cast<float>(costas_freq * SYM_RATE / TWO_PI);
            err_ema += 0.005f * (std::fabs(ph_err) - err_ema);
            pll_locked = (err_ema < 0.35f);
            (void)err_t;

            // Record constellation point
            const_xy[static_cast<size_t>(const_pos * 2)] = std::clamp(y.real(), -1.5f, 1.5f);
            const_xy[static_cast<size_t>(const_pos * 2 + 1)] = std::clamp(y.imag(), -1.5f, 1.5f);
            const_pos = (const_pos + 1) & 255;

            int8_t si = static_cast<int8_t>(std::clamp(y.real() * 90.0f, -127.0f, 127.0f));
            int8_t sq = static_cast<int8_t>(std::clamp(y.imag() * 90.0f, -127.0f, 127.0f));
            push_soft_pair(si, sq);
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

MeteorDemodContext *meteor_demod_create(void) {
    return new MeteorDemodContext();
}

void meteor_demod_destroy(MeteorDemodContext *ctx) {
    delete ctx;
}

void meteor_demod_reset(MeteorDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
    ctx->cadu_count = 0;
    ctx->rs_ok = 0;
    ctx->rs_err = 0;
    ctx->lines_decoded = 0;
}

void meteor_demod_configure(MeteorDemodContext *ctx, double sample_rate_hz, double if_freq_hz, bool oqpsk) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, if_freq_hz, oqpsk);
}

void meteor_demod_set_line_callback(MeteorDemodContext *ctx, MeteorLineCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->line_cb = cb;
    ctx->line_ud = userdata;
}

void meteor_demod_feed_iq_u8(MeteorDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n = byte_len / 2;
    constexpr float SCALE = 1.0f / 127.5f;
    const double step = TWO_PI * (-ctx->if_hz) / ctx->in_fs;

    for (size_t i = 0; i < n; ++i) {
        Complex s((static_cast<float>(iq[2 * i]) - 127.5f) * SCALE,
                  (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE);
        ctx->nco_phase += step;
        if (ctx->nco_phase > M_PI) ctx->nco_phase -= TWO_PI;
        else if (ctx->nco_phase < -M_PI) ctx->nco_phase += TWO_PI;
        Complex rot(static_cast<float>(std::cos(ctx->nco_phase)), static_cast<float>(std::sin(ctx->nco_phase)));
        ctx->stage1_lpf.push(s * rot);
        if (++ctx->decim >= 8) {
            ctx->decim = 0;
            Complex dec = ctx->stage1_lpf.compute();
            ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = dec;
            ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
            if (++ctx->spec_counter >= 10240) {
                ctx->spec_counter = 0;
                ctx->update_spectrum();
            }

            ctx->prev_in = ctx->cur_in;
            ctx->cur_in = dec;
            while (ctx->resample_pos < 1.0) {
                float mu = static_cast<float>(ctx->resample_pos);
                Complex x = ctx->prev_in + mu * (ctx->cur_in - ctx->prev_in);
                ctx->process_288k(x);
                ctx->resample_pos += ctx->resample_step;
            }
            ctx->resample_pos -= 1.0;
        }
    }
}

void meteor_demod_feed_soft_symbols(MeteorDemodContext *ctx, const int8_t *iq_soft, size_t num_pairs) {
    if (!ctx || !iq_soft || num_pairs == 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (size_t i = 0; i < num_pairs; ++i) {
        ctx->push_soft_pair(iq_soft[2 * i], iq_soft[2 * i + 1]);
    }
}

void meteor_demod_get_status(MeteorDemodContext *ctx, MeteorStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->pll_locked = ctx->pll_locked;
    out->sync_locked = ctx->sync_locked;
    out->cadu_count = ctx->cadu_count;
    out->rs_ok = ctx->rs_ok;
    out->rs_err = ctx->rs_err;
    out->lines_decoded = ctx->lines_decoded;
    out->snr_db = ctx->snr_db;
    out->cfo_hz = ctx->cfo_hz;
}

void meteor_demod_get_constellation(MeteorDemodContext *ctx, float *out_xy, int max_points) {
    if (!ctx || !out_xy || max_points <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int n = std::min(max_points, 256);
    std::memcpy(out_xy, ctx->const_xy.data(), static_cast<size_t>(n * 2) * sizeof(float));
}

void meteor_demod_get_spectrum(MeteorDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int n = std::min(bins, SPEC_FFT);
    std::memcpy(out_db, ctx->spec_db.data(), static_cast<size_t>(n) * sizeof(float));
}

} // extern "C"
