#include "include/wspr_demod.h"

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
constexpr double FS_MID = 12000.0;  // 48000 / 4
constexpr double FS_BASE = 375.0;   // 12000 / 32 -> 256 samples / WSPR symbol
constexpr int SYM_SAMPLES = 256;
constexpr int HALF_SYM = 128;
constexpr int FFT_N = 512;          // 375 / 512 = 0.732421875 Hz/bin (1 tone spacing = 2 bins)
constexpr int FFT_LOG2 = 9;
constexpr int MAX_BASE_SAMPLES = 116 * 375; // 43500
constexpr int NSYMS = 162;

constexpr uint32_t POLY1 = 0xF2D05351u;
constexpr uint32_t POLY2 = 0xE4613C47u;

// Official WSPR-2 162-bit synchronization vector (pr3)
constexpr uint8_t WSPR_SYNC[NSYMS] = {
    1,1,0,0,0,0,0,0,1,0, 0,0,1,1,1,0,0,0,1,0,
    0,1,0,1,1,1,1,0,0,0, 0,0,0,0,1,0,0,1,0,1,
    0,0,0,0,0,0,1,0,1,1, 0,0,1,1,0,1,0,0,0,1,
    1,0,1,0,0,0,0,1,1,0, 1,0,1,0,1,0,1,0,0,1,
    0,0,1,0,1,1,0,0,0,1, 1,0,1,0,1,0,0,0,1,0,
    0,0,0,0,1,0,0,1,0,0, 1,1,1,0,1,1,0,0,1,1,
    0,1,0,0,0,1,1,1,0,0, 0,0,0,1,0,1,0,0,1,1,
    0,0,0,0,0,0,0,1,1,0, 1,0,1,1,0,0,0,1,1,0,
    0,0
};

inline uint8_t bitrev8(uint8_t x) {
    uint8_t r = 0;
    for (int i = 0; i < 8; ++i) {
        r = static_cast<uint8_t>((r << 1) | (x & 1u));
        x >>= 1;
    }
    return r;
}

inline int parity32(uint32_t x) {
    return __builtin_parity(x);
}

template <typename T>
class FirLpf {
public:
    void design(int taps, double cutoff_hz, double fs) {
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

private:
    int taps_ = 0;
    std::vector<float> coeffs_;
    std::vector<T> hist_;
    int pos_ = 0;
};

// K=32 rate-1/2 Fano sequential decoder for 81-bit WSPR frames (50 data + 31 zero tail)
bool fano_decode_81(const int8_t *symbols, uint8_t *out_bytes, int max_cycles_per_bit = 10000) {
    struct Node {
        uint32_t encstate = 0;
        int gamma = 0;
        int tm[2] = {0, 0};
        int i = 0;
    };
    constexpr int NBITS = 81;
    constexpr int DELTA = 60;
    // Branch metric table (scaled by soft symbol [-127..+127])
    auto branch_metric = [](int s0, int s1, int c0, int c1) -> int {
        int m0 = c0 ? s0 : -s0;
        int m1 = c1 ? s1 : -s1;
        // Soft correlation minus small bias (~0.45 * 2 * 127 ≈ 57) -> scaled nicely
        return ((m0 + m1) >> 1) - 42;
    };

    std::array<Node, NBITS + 1> nodes{};
    int np = 0;
    int t = 0;
    int cycles = 0;
    const int max_total = max_cycles_per_bit * NBITS;

    auto compute_tm = [&](int idx) {
        uint32_t st = nodes[idx].encstate;
        int s0 = symbols[idx * 2];
        int s1 = symbols[idx * 2 + 1];
        for (int b = 0; b < 2; ++b) {
            uint32_t ns = (st << 1) | static_cast<uint32_t>(b);
            int c0 = parity32(ns & POLY1);
            int c1 = parity32(ns & POLY2);
            nodes[idx].tm[b] = branch_metric(s0, s1, c0, c1);
        }
        // Order: index 0 holds best branch? Keep tm[0] for bit 0, tm[1] for bit 1, sort via flag
    };

    auto best_bit = [&](int idx, int rank) -> int {
        if (nodes[idx].tm[1] > nodes[idx].tm[0]) return rank == 0 ? 1 : 0;
        return rank == 0 ? 0 : 1;
    };

    nodes[0].encstate = 0;
    nodes[0].gamma = 0;
    nodes[0].i = 0;
    compute_tm(0);

    bool backed = false;
    while (cycles++ < max_total) {
        if (np == NBITS) {
            // Reached end successfully; extract 50 data bits
            std::memset(out_bytes, 0, 11);
            for (int k = 0; k < 50; ++k) {
                int bit = nodes[k + 1].encstate & 1u;
                if (bit) {
                    out_bytes[k / 8] |= static_cast<uint8_t>(1u << (7 - (k % 8)));
                }
            }
            return true;
        }

        // Tail bits (np >= 50) must be 0
        int choice = (np >= 50) ? 0 : best_bit(np, nodes[np].i);
        int ng = nodes[np].gamma + nodes[np].tm[choice];
        if (ng >= t) {
            if (!backed && nodes[np].gamma < t + DELTA) {
                while (ng >= t + DELTA) t += DELTA;
            }
            nodes[np + 1].encstate = (nodes[np].encstate << 1) | static_cast<uint32_t>(choice);
            nodes[np + 1].gamma = ng;
            nodes[np + 1].i = 0;
            np++;
            backed = false;
            if (np < NBITS) compute_tm(np);
            continue;
        }

        // Look back
        while (true) {
            if (np == 0 || nodes[np - 1].gamma < t) {
                t -= DELTA;
                backed = false;
                if (np > 0 && np < NBITS) nodes[np].i = 0;
                break;
            }
            np--;
            if (np < 50 && nodes[np].i == 0) {
                nodes[np].i = 1;
                backed = true;
                break;
            }
            backed = true;
        }
    }
    return false;
}

bool unpack_wspr_message(const uint8_t *bytes, char *call_out, char *grid_out, int *power_out) {
    uint32_t n = (static_cast<uint32_t>(bytes[0]) << 20) |
                 (static_cast<uint32_t>(bytes[1]) << 12) |
                 (static_cast<uint32_t>(bytes[2]) << 4) |
                 (static_cast<uint32_t>(bytes[3]) >> 4);
    uint32_t m = ((static_cast<uint32_t>(bytes[3]) & 0x0Fu) << 18) |
                 (static_cast<uint32_t>(bytes[4]) << 10) |
                 (static_cast<uint32_t>(bytes[5]) << 2) |
                 (static_cast<uint32_t>(bytes[6]) >> 6);

    if (n >= 262177560u) return false;
    uint32_t ng = m >> 7;
    int pwr = static_cast<int>(m & 0x7Fu) - 64;
    if (pwr < 0 || pwr > 60) return false;
    if (ng >= 180u * 180u) return false;

    // Decode callsign
    char c[7] = {};
    int c5 = static_cast<int>(n % 27); n /= 27;
    int c4 = static_cast<int>(n % 27); n /= 27;
    int c3 = static_cast<int>(n % 27); n /= 27;
    int c2 = static_cast<int>(n % 10); n /= 10;
    int c1 = static_cast<int>(n % 36); n /= 36;
    int c0 = static_cast<int>(n);
    if (c0 < 0 || c0 >= 37) return false;

    auto dec37 = [](int v) -> char {
        if (v < 10) return static_cast<char>('0' + v);
        if (v < 36) return static_cast<char>('A' + (v - 10));
        return ' ';
    };
    auto dec27 = [](int v) -> char {
        if (v < 26) return static_cast<char>('A' + v);
        return ' ';
    };
    c[0] = dec37(c0);
    c[1] = dec37(c1);
    c[2] = static_cast<char>('0' + c2);
    c[3] = dec27(c3);
    c[4] = dec27(c4);
    c[5] = dec27(c5);
    c[6] = '\0';

    // Trim spaces
    std::string cs;
    for (int i = 0; i < 6; ++i) {
        if (c[i] != ' ') cs.push_back(c[i]);
    }
    if (cs.size() < 3) return false;
    for (char ch : cs) {
        if (!((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9'))) return false;
    }

    // Decode 4-char Maidenhead grid
    uint32_t d1 = ng / 180u;
    uint32_t d2 = ng % 180u;
    if (d1 > 179u) return false;
    uint32_t lon_idx = 179u - d1;
    char g[5];
    g[0] = static_cast<char>('A' + lon_idx / 10u);
    g[1] = static_cast<char>('A' + d2 / 10u);
    g[2] = static_cast<char>('0' + lon_idx % 10u);
    g[3] = static_cast<char>('0' + d2 % 10u);
    g[4] = '\0';
    if (g[0] < 'A' || g[0] > 'R' || g[1] < 'A' || g[1] > 'R') return false;

    std::strncpy(call_out, cs.c_str(), 15);
    call_out[15] = '\0';
    std::strncpy(grid_out, g, 7);
    grid_out[7] = '\0';
    *power_out = pwr;
    return true;
}

} // namespace

struct WsprDemodContext {
    std::mutex mutex;
    WsprSpotCallback cb = nullptr;
    void *ud = nullptr;

    double nco_phase = 0.0;
    FirLpf<Complex> lpf1;
    FirLpf<Complex> lpf2;
    int decim1 = 0;
    int decim2 = 0;

    std::vector<Complex> slot_buf;
    int64_t current_slot = -1;
    bool slot_decoded = false;
    bool decoding = false;
    uint64_t total_decoded = 0;
    int last_slot_decoded = 0;
    float signal_level = 0.0f;

    // Live waterfall FFT on 375 Hz baseband
    FFTSetup fft = nullptr;
    std::array<float, FFT_N> hann{};
    std::array<Complex, FFT_N> wf_ring{};
    int wf_pos = 0;
    int wf_acc = 0;
    std::array<float, FFT_N> wf_db{};

    WsprDemodContext() {
        lpf1.design(31, 2400.0, FS_IN);
        lpf2.design(63, 150.0, FS_MID);
        fft = vDSP_create_fftsetup(FFT_LOG2, kFFTRadix2);
        for (int i = 0; i < FFT_N; ++i) {
            hann[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (FFT_N - 1))));
        }
        wf_db.fill(-90.0f);
        slot_buf.reserve(MAX_BASE_SAMPLES);
    }

    ~WsprDemodContext() {
        if (fft) {
            vDSP_destroy_fftsetup(fft);
            fft = nullptr;
        }
    }

    void reset_all() {
        nco_phase = 0.0;
        lpf1.reset();
        lpf2.reset();
        decim1 = 0;
        decim2 = 0;
        slot_buf.clear();
        current_slot = -1;
        slot_decoded = false;
        decoding = false;
        wf_ring.fill(Complex(0.0f, 0.0f));
        wf_pos = 0;
        wf_acc = 0;
        wf_db.fill(-90.0f);
    }

    void update_wf_fft() {
        std::array<float, FFT_N> re{}, im{};
        for (int i = 0; i < FFT_N; ++i) {
            int idx = (wf_pos + i) & (FFT_N - 1);
            re[static_cast<size_t>(i)] = wf_ring[static_cast<size_t>(idx)].real() * hann[static_cast<size_t>(i)];
            im[static_cast<size_t>(i)] = wf_ring[static_cast<size_t>(idx)].imag() * hann[static_cast<size_t>(i)];
        }
        DSPSplitComplex sp{re.data(), im.data()};
        vDSP_fft_zip(fft, &sp, 1, FFT_LOG2, FFT_FORWARD);
        constexpr int HALF = FFT_N / 2;
        for (int i = 0; i < FFT_N; ++i) {
            int src = (i + HALF) & (FFT_N - 1);
            float p = (re[static_cast<size_t>(src)] * re[static_cast<size_t>(src)] +
                       im[static_cast<size_t>(src)] * im[static_cast<size_t>(src)]) / (FFT_N * FFT_N * 0.25f);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            wf_db[static_cast<size_t>(i)] = 0.65f * wf_db[static_cast<size_t>(i)] + 0.35f * db;
        }
    }

    int decode_buffer(const std::vector<Complex> &buf, double slot_utc) {
        const int n_samp = static_cast<int>(buf.size());
        const int min_needed = NSYMS * SYM_SAMPLES; // 41472 samples (110.592 s)
        if (n_samp < min_needed) return 0;

        decoding = true;
        // Half-symbol stride = 128 samples (0.3413 s)
        const int n_steps = (n_samp - FFT_N) / HALF_SYM + 1;
        if (n_steps < NSYMS * 2) {
            decoding = false;
            return 0;
        }

        // Compute power spectrogram across bins [-180..+180] relative to DC (1500 Hz ± 132 Hz)
        constexpr int MIN_BIN = -180;
        constexpr int MAX_BIN = 180;
        constexpr int N_BINS = MAX_BIN - MIN_BIN + 1;
        std::vector<float> pwr(static_cast<size_t>(n_steps * N_BINS), 0.0f);
        std::array<float, FFT_N> re{}, im{};

        float total_noise_acc = 0.0f;
        size_t total_noise_cnt = 0;

        for (int t = 0; t < n_steps; ++t) {
            int off = t * HALF_SYM;
            for (int i = 0; i < FFT_N; ++i) {
                const Complex &s = buf[static_cast<size_t>(off + i)];
                re[static_cast<size_t>(i)] = s.real() * hann[static_cast<size_t>(i)];
                im[static_cast<size_t>(i)] = s.imag() * hann[static_cast<size_t>(i)];
            }
            DSPSplitComplex sp{re.data(), im.data()};
            vDSP_fft_zip(fft, &sp, 1, FFT_LOG2, FFT_FORWARD);
            for (int b = MIN_BIN; b <= MAX_BIN; ++b) {
                int src = (b + FFT_N) & (FFT_N - 1);
                float p = re[static_cast<size_t>(src)] * re[static_cast<size_t>(src)] +
                          im[static_cast<size_t>(src)] * im[static_cast<size_t>(src)];
                pwr[static_cast<size_t>(t * N_BINS + (b - MIN_BIN))] = p;
                total_noise_acc += p;
                total_noise_cnt++;
            }
        }
        const float avg_bin_pwr = std::max(total_noise_acc / std::max<size_t>(1, total_noise_cnt), 1e-12f);

        // Find sync candidates across (freq_bin, dt_step)
        struct Cand {
            float score;
            int bin;
            int dt;
        };
        std::vector<Cand> cands;
        const int max_dt = std::min(20, n_steps - (NSYMS - 1) * 2);
        // Each WSPR tone spacing = 1.46484375 Hz = exactly 2 FFT bins at 375/512 Hz/bin
        for (int b = MIN_BIN + 2; b <= MAX_BIN - 8; ++b) {
            float best_score = 0.0f;
            int best_dt = 0;
            for (int dt = 0; dt < max_dt; ++dt) {
                float sync_sum = 0.0f;
                for (int s = 0; s < NSYMS; ++s) {
                    const int row = (dt + s * 2) * N_BINS + (b - MIN_BIN);
                    float p0 = pwr[static_cast<size_t>(row + 0)];
                    float p1 = pwr[static_cast<size_t>(row + 2)];
                    float p2 = pwr[static_cast<size_t>(row + 4)];
                    float p3 = pwr[static_cast<size_t>(row + 6)];
                    float odd = p1 + p3;
                    float even = p0 + p2;
                    sync_sum += WSPR_SYNC[s] ? (odd - even) : (even - odd);
                }
                if (sync_sum > best_score) {
                    best_score = sync_sum;
                    best_dt = dt;
                }
            }
            if (best_score > avg_bin_pwr * 10.0f) {
                cands.push_back({best_score, b, best_dt});
            }
        }

        std::sort(cands.begin(), cands.end(), [](const Cand &a, const Cand &b) {
            return a.score > b.score;
        });

        int found = 0;
        std::vector<int> decoded_bins;
        const int max_try = std::min<int>(static_cast<int>(cands.size()), 40);

        for (int ci = 0; ci < max_try; ++ci) {
            const Cand &cand = cands[static_cast<size_t>(ci)];
            bool dup = false;
            for (int db : decoded_bins) {
                if (std::abs(db - cand.bin) <= 4) { dup = true; break; }
            }
            if (dup) continue;

            // Extract 162 soft metrics aligned with sync
            std::array<float, NSYMS> soft_f{};
            float max_abs = 1e-6f;
            float sig_pwr_sum = 0.0f;
            for (int s = 0; s < NSYMS; ++s) {
                const int row = (cand.dt + s * 2) * N_BINS + (cand.bin - MIN_BIN);
                float p0 = pwr[static_cast<size_t>(row + 0)];
                float p1 = pwr[static_cast<size_t>(row + 2)];
                float p2 = pwr[static_cast<size_t>(row + 4)];
                float p3 = pwr[static_cast<size_t>(row + 6)];
                float m = WSPR_SYNC[s] ? (p3 - p1) : (p2 - p0);
                soft_f[static_cast<size_t>(s)] = m;
                float am = std::fabs(m);
                if (am > max_abs) max_abs = am;
                sig_pwr_sum += std::max({p0, p1, p2, p3});
            }

            // De-interleave using WSPR bit-reversal table
            std::array<int8_t, NSYMS> soft_deint{};
            int p = 0;
            for (int i = 0; i < 256 && p < NSYMS; ++i) {
                uint8_t j = bitrev8(static_cast<uint8_t>(i));
                if (j < NSYMS) {
                    float v = std::clamp(soft_f[j] / max_abs * 127.0f, -127.0f, 127.0f);
                    soft_deint[static_cast<size_t>(p++)] = static_cast<int8_t>(std::lround(v));
                }
            }

            uint8_t payload[11] = {};
            if (fano_decode_81(soft_deint.data(), payload, 8000)) {
                WsprSpotC spot{};
                if (unpack_wspr_message(payload, spot.callsign, spot.grid, &spot.power_dbm)) {
                    spot.utc_epoch_sec = slot_utc;
                    // Signal frequency = center of 4 tones (1500 + (bin + 3) * 0.732421875)
                    spot.freq_hz = 1500.0f + static_cast<float>(cand.bin + 3) * static_cast<float>(FS_BASE / FFT_N);
                    spot.dt_sec = static_cast<float>(cand.dt * HALF_SYM) / static_cast<float>(FS_BASE) - 1.0f;
                    // Reference bandwidth conversion: 1.46 Hz bin -> 2500 Hz noise BW
                    float sig_per_sym = sig_pwr_sum / static_cast<float>(NSYMS);
                    float snr_bin = std::max(sig_per_sym / avg_bin_pwr - 1.0f, 0.01f);
                    spot.snr_db = 10.0f * std::log10(snr_bin) - 10.0f * std::log10(2500.0f / static_cast<float>(FS_BASE / FFT_N * 2.0));
                    decoded_bins.push_back(cand.bin);
                    total_decoded++;
                    found++;
                    if (cb) cb(&spot, ud);
                }
            }
        }

        last_slot_decoded = found;
        decoding = false;
        return found;
    }
};

extern "C" {

WsprDemodContext *wspr_demod_create(void) {
    return new WsprDemodContext();
}

void wspr_demod_destroy(WsprDemodContext *ctx) {
    delete ctx;
}

void wspr_demod_reset(WsprDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_all();
}

void wspr_demod_set_callback(WsprDemodContext *ctx, WsprSpotCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void wspr_demod_feed_audio_48k(
    WsprDemodContext *ctx,
    const float *mono,
    int count,
    double utc_epoch_sec
) {
    if (!ctx || !mono || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);

    const int64_t slot = static_cast<int64_t>(std::floor(utc_epoch_sec / 120.0));
    const double slot_sec = utc_epoch_sec - static_cast<double>(slot) * 120.0;

    if (ctx->current_slot != slot) {
        if (ctx->current_slot >= 0 && !ctx->slot_decoded && ctx->slot_buf.size() >= static_cast<size_t>(NSYMS * SYM_SAMPLES)) {
            ctx->decode_buffer(ctx->slot_buf, static_cast<double>(ctx->current_slot) * 120.0);
        }
        ctx->current_slot = slot;
        ctx->slot_decoded = false;
        ctx->slot_buf.clear();
    }

    float max_abs = 0.0f;
    for (int i = 0; i < count; ++i) {
        float x = mono[i];
        float ax = std::fabs(x);
        if (ax > max_abs) max_abs = ax;

        ctx->nco_phase += TWO_PI * (-1500.0) / FS_IN;
        if (ctx->nco_phase > M_PI) ctx->nco_phase -= TWO_PI;
        else if (ctx->nco_phase < -M_PI) ctx->nco_phase += TWO_PI;
        Complex mixed(x * static_cast<float>(std::cos(ctx->nco_phase)),
                      x * static_cast<float>(std::sin(ctx->nco_phase)));
        ctx->lpf1.push(mixed);
        if (++ctx->decim1 >= 4) {
            ctx->decim1 = 0;
            Complex m1 = ctx->lpf1.compute();
            ctx->lpf2.push(m1);
            if (++ctx->decim2 >= 32) {
                ctx->decim2 = 0;
                Complex base = ctx->lpf2.compute();
                if (ctx->slot_buf.size() < MAX_BASE_SAMPLES) {
                    ctx->slot_buf.push_back(base);
                }
                ctx->wf_ring[static_cast<size_t>(ctx->wf_pos)] = base;
                ctx->wf_pos = (ctx->wf_pos + 1) & (FFT_N - 1);
                if (++ctx->wf_acc >= 94) { // ~4 Hz waterfall update
                    ctx->wf_acc = 0;
                    ctx->update_wf_fft();
                }
            }
        }
    }
    ctx->signal_level = 0.7f * ctx->signal_level + 0.3f * max_abs;

    if (!ctx->slot_decoded && slot_sec >= 113.5 && ctx->slot_buf.size() >= static_cast<size_t>(NSYMS * SYM_SAMPLES)) {
        ctx->slot_decoded = true;
        ctx->decode_buffer(ctx->slot_buf, static_cast<double>(slot) * 120.0);
    }
}

void wspr_demod_force_decode_now(WsprDemodContext *ctx, double utc_epoch_sec) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (ctx->slot_buf.size() >= static_cast<size_t>(NSYMS * SYM_SAMPLES)) {
        double slot_utc = (ctx->current_slot >= 0) ? static_cast<double>(ctx->current_slot) * 120.0 : utc_epoch_sec;
        ctx->slot_decoded = true;
        ctx->decode_buffer(ctx->slot_buf, slot_utc);
    }
}

void wspr_demod_get_status(WsprDemodContext *ctx, WsprStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    double prog = std::clamp(static_cast<double>(ctx->slot_buf.size()) / (120.0 * FS_BASE), 0.0, 1.0);
    out->slot_progress = static_cast<float>(prog);
    out->slot_seconds_remaining = std::max(0, 120 - static_cast<int>(ctx->slot_buf.size() / FS_BASE));
    out->decoding = ctx->decoding;
    out->total_decoded = ctx->total_decoded;
    out->last_slot_decoded = ctx->last_slot_decoded;
    out->signal_level = ctx->signal_level;
}

void wspr_demod_get_waterfall_row(WsprDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    // Display 1350..1650 Hz (offsets -150..+150 Hz around 1500 Hz)
    constexpr double BIN_HZ = FS_BASE / FFT_N; // 0.732421875 Hz
    for (int i = 0; i < bins; ++i) {
        double freq_off = -150.0 + 300.0 * (static_cast<double>(i) / std::max(1, bins - 1));
        int src = std::clamp(static_cast<int>(std::lround(FFT_N / 2 + freq_off / BIN_HZ)), 0, FFT_N - 1);
        out_db[i] = ctx->wf_db[static_cast<size_t>(src)];
    }
}

} // extern "C"
