#include "include/vdl2_demod.h"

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
constexpr double SYM_RATE = 10500.0;
constexpr double INTERM_FS = 210000.0; // 20 sps
constexpr double BASE_FS = 105000.0;   // 10 sps
constexpr int SPS = 10;
constexpr int MAX_CHANS = 4;
constexpr int MAX_RS_ROWS = 16;
constexpr int RS_K = 249;
constexpr int RS_N = 255;
constexpr int RS_NROOTS = 6;
constexpr int RS_FCR = 120;
constexpr int SPEC_FFT = 256;
constexpr int UW_LEN = 16;
constexpr int RING_SIZE = 256;
constexpr int RING_MASK = RING_SIZE - 1;

// ICAO Annex 10 Vol III VDL Mode 2 Unique Word differential phase steps (× π/4)
// Triplets: 000 010 011 110 000 001 101 110 001 100 011 111 101 111 100 010
// Octants:    0   3   2   4   0   1   6   4   1   7   2   5   6   5   7   3
constexpr int UW_DPHI[UW_LEN - 1] = {3, 2, 4, 0, 1, 6, 4, 1, 7, 2, 5, 6, 5, 7, 3};

// Gray mapping octant (0..7) -> 3-bit triplet (MSB first: bit0, bit1, bit2)
constexpr uint8_t OCT_TO_GRAY[8] = {
    0b000, // 0°
    0b001, // 45°
    0b011, // 90°
    0b010, // 135°
    0b110, // 180°
    0b111, // 225°
    0b101, // 270°
    0b100, // 315°
};

// ICAO (25, 20) Header FEC parity-check matrix columns (5-bit syndromes)
constexpr int HEADER_H[25] = {
    0b00110, 0b00111, 0b01001, 0b01010, 0b01011,
    0b01100, 0b01110, 0b01111, 0b10001, 0b10011,
    0b10101, 0b10110, 0b11000, 0b11001, 0b11010,
    0b11011, 0b11100, 0b11101, 0b11110, 0b11111,
    0b10000, 0b01000, 0b00100, 0b00010, 0b00001,
};

inline uint32_t reverse_bits(uint32_t bits, int n) {
    uint32_t out = 0;
    for (int i = 0; i < n; ++i) {
        out = (out << 1) | (bits & 1u);
        bits >>= 1;
    }
    return out;
}

inline double wrap_pi(double x) {
    while (x > M_PI) x -= TWO_PI;
    while (x < -M_PI) x += TWO_PI;
    return x;
}

// ISO-3309 / HDLC CRC-16 (poly 0x8408 reflected, init 0xFFFF, good residue 0xF0B8)
uint16_t hdlc_crc16(const uint8_t *data, size_t len) {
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

// GF(2^8) primitive poly x^8 + x^7 + x^2 + x + 1 (0x187)
struct RsDecoder {
    std::array<uint8_t, 256> alpha_to{};
    std::array<uint8_t, 256> index_of{};

    RsDecoder() {
        uint16_t x = 1;
        index_of.fill(255);
        for (int i = 0; i < 255; ++i) {
            alpha_to[static_cast<size_t>(i)] = static_cast<uint8_t>(x);
            index_of[static_cast<size_t>(x)] = static_cast<uint8_t>(i);
            x <<= 1;
            if (x & 0x100u) x ^= 0x187u;
        }
        alpha_to[255] = 0;
        index_of[0] = 255;
    }

    inline int mod255(int x) const {
        while (x >= 255) {
            x -= 255;
            x = (x >> 8) + (x & 255);
        }
        return x;
    }

    inline uint8_t mul(uint8_t a, uint8_t b) const {
        if (a == 0 || b == 0) return 0;
        return alpha_to[static_cast<size_t>(mod255(index_of[a] + index_of[b]))];
    }

    inline uint8_t inv(uint8_t a) const {
        if (a == 0) return 0;
        int e = (255 - index_of[a]) % 255;
        return alpha_to[static_cast<size_t>(e)];
    }

    // Decodes RS(255, 249) codeword in place.
    // Returns number of corrected symbols (>= 0), or -1 on uncorrectable error.
    int decode(uint8_t *data, const int *eras_pos, int no_eras) const {
        // Compute syndromes S[i] = data(alpha^(FCR + i))
        std::array<uint8_t, RS_NROOTS> syn{};
        uint8_t syn_or = 0;
        for (int i = 0; i < RS_NROOTS; ++i) {
            uint8_t s = data[0];
            int root_exp = RS_FCR + i;
            for (int j = 1; j < RS_N; ++j) {
                if (s == 0) {
                    s = data[j];
                } else {
                    s = static_cast<uint8_t>(data[j] ^ alpha_to[static_cast<size_t>(mod255(index_of[s] + root_exp))]);
                }
            }
            syn[static_cast<size_t>(i)] = s;
            syn_or |= s;
        }
        if (syn_or == 0) {
            return 0; // Clean codeword
        }

        // Initialize erasure locator polynomial Lambda(x)
        std::array<uint8_t, RS_NROOTS + 1> lambda{};
        lambda[0] = 1;
        for (int k = 0; k < no_eras; ++k) {
            int pos = eras_pos[k];
            if (pos < 0 || pos >= RS_N) return -1;
            uint8_t x = alpha_to[static_cast<size_t>(mod255(RS_N - 1 - pos))];
            for (int i = RS_NROOTS; i >= 1; --i) {
                lambda[static_cast<size_t>(i)] ^= mul(lambda[static_cast<size_t>(i - 1)], x);
            }
        }

        // Berlekamp-Massey for remaining errors + erasures
        std::array<uint8_t, RS_NROOTS + 1> b = lambda;
        int L = no_eras;
        int m = 1;
        uint8_t bb = 1;

        for (int n = no_eras; n < RS_NROOTS; ++n) {
            uint8_t d = 0;
            for (int i = 0; i <= L; ++i) {
                d ^= mul(lambda[static_cast<size_t>(i)], syn[static_cast<size_t>(n - i)]);
            }
            if (d == 0) {
                m++;
            } else {
                auto t = lambda;
                uint8_t coef = mul(d, inv(bb));
                for (int i = 0; i + m <= RS_NROOTS; ++i) {
                    lambda[static_cast<size_t>(i + m)] ^= mul(coef, b[static_cast<size_t>(i)]);
                }
                if (2 * L <= n + no_eras) {
                    L = n + 1 + no_eras - L;
                    b = t;
                    bb = d;
                    m = 1;
                } else {
                    m++;
                }
            }
        }

        int deg_lambda = 0;
        for (int i = 1; i <= RS_NROOTS; ++i) {
            if (lambda[static_cast<size_t>(i)] != 0) deg_lambda = i;
        }
        if (deg_lambda == 0 || deg_lambda > L || (2 * deg_lambda - no_eras) > RS_NROOTS) {
            return -1;
        }

        // Chien search: roots of Lambda(X_k^-1) = 0
        std::array<int, RS_NROOTS> root_pos{};
        std::array<uint8_t, RS_NROOTS> root_inv{};
        int found = 0;
        for (int i = 0; i < RS_N; ++i) {
            uint8_t x_inv = alpha_to[static_cast<size_t>(i)]; // alpha^i
            uint8_t sum = lambda[0];
            uint8_t xp = x_inv;
            for (int j = 1; j <= deg_lambda; ++j) {
                sum ^= mul(lambda[static_cast<size_t>(j)], xp);
                xp = mul(xp, x_inv);
            }
            if (sum == 0) {
                // x_inv = X_k^-1 = alpha^i => X_k = alpha^(-i) = alpha^(255-i) => pos = 254 - (255-i)%255
                int x_exp = (255 - i) % 255;
                int pos = 254 - x_exp;
                if (pos >= 0 && pos < RS_N && found < RS_NROOTS) {
                    root_pos[static_cast<size_t>(found)] = pos;
                    root_inv[static_cast<size_t>(found)] = x_inv;
                    found++;
                }
            }
        }
        if (found != deg_lambda) {
            return -1;
        }

        // Error evaluator polynomial Omega(x) = S(x) * Lambda(x) mod x^NROOTS
        std::array<uint8_t, RS_NROOTS> omega{};
        for (int i = 0; i < RS_NROOTS; ++i) {
            uint8_t s = 0;
            for (int j = 0; j <= i; ++j) {
                s ^= mul(syn[static_cast<size_t>(i - j)], lambda[static_cast<size_t>(j)]);
            }
            omega[static_cast<size_t>(i)] = s;
        }

        // Forney algorithm: e_k = X_k^(1 - FCR) * Omega(X_k^-1) / Lambda'(X_k^-1)
        int corrected = 0;
        for (int k = 0; k < found; ++k) {
            uint8_t x_inv = root_inv[static_cast<size_t>(k)];
            int x_exp = (255 - index_of[x_inv]) % 255;
            // Lambda'(x) in char 2: only odd powers of x remain
            uint8_t den = 0;
            uint8_t xp = 1;
            uint8_t x2 = mul(x_inv, x_inv);
            for (int j = 1; j <= deg_lambda; j += 2) {
                den ^= mul(lambda[static_cast<size_t>(j)], xp);
                xp = mul(xp, x2);
            }
            if (den == 0) return -1;

            uint8_t num = 0;
            uint8_t p = 1;
            for (int j = 0; j < RS_NROOTS; ++j) {
                num ^= mul(omega[static_cast<size_t>(j)], p);
                p = mul(p, x_inv);
            }
            // Multiply by X_k^(1 - FCR)
            int scale_exp = ((1 - RS_FCR) * x_exp) % 255;
            if (scale_exp < 0) scale_exp += 255;
            uint8_t err_mag = mul(alpha_to[static_cast<size_t>(scale_exp)], mul(num, inv(den)));
            if (err_mag != 0) {
                int pos = root_pos[static_cast<size_t>(k)];
                data[pos] ^= err_mag;
                bool is_erasure = false;
                for (int e = 0; e < no_eras; ++e) {
                    if (eras_pos[e] == pos) {
                        is_erasure = true;
                        break;
                    }
                }
                if (!is_erasure) {
                    corrected++;
                }
            }
        }
        return corrected;
    }
};

// (25, 20) Soft-decision MAP/Viterbi decoder for ICAO VDL2 burst header
class HeaderFecDecoder {
public:
    void init() {
        pb_[0].fill(0.0);
        pb_[0][0] = 1.0;
    }

    void add(float prob_one, int n) {
        hard_[static_cast<size_t>(n)] = (prob_one > 0.5f) ? 1 : 0;
        double p1 = std::clamp(static_cast<double>(prob_one), 1e-4, 1.0 - 1e-4);
        double p0 = 1.0 - p1;
        auto &cur = pb_[static_cast<size_t>(n)];
        auto &nxt = pb_[static_cast<size_t>(n + 1)];
        nxt.fill(0.0);
        int h = HEADER_H[n];
        for (int s = 0; s < 32; ++s) {
            double ps = cur[static_cast<size_t>(s)];
            if (ps <= 0.0) continue;
            // bit = 0 -> stay at s
            double np0 = ps * p0;
            if (np0 > nxt[static_cast<size_t>(s)]) {
                nxt[static_cast<size_t>(s)] = np0;
                bk_[static_cast<size_t>(n + 1)][static_cast<size_t>(s)] = s;
                bit_[static_cast<size_t>(n + 1)][static_cast<size_t>(s)] = 0;
            }
            // bit = 1 -> transition to s ^ h
            int ns = s ^ h;
            double np1 = ps * p1;
            if (np1 > nxt[static_cast<size_t>(ns)]) {
                nxt[static_cast<size_t>(ns)] = np1;
                bk_[static_cast<size_t>(n + 1)][static_cast<size_t>(ns)] = s;
                bit_[static_cast<size_t>(n + 1)][static_cast<size_t>(ns)] = 1;
            }
        }
    }

    int mismatch_count() const {
        int s = 0;
        int errs = 0;
        for (int n = 25; n >= 1; --n) {
            int b = bit_[static_cast<size_t>(n)][static_cast<size_t>(s)];
            if (b != hard_[static_cast<size_t>(n - 1)]) errs++;
            s = bk_[static_cast<size_t>(n)][static_cast<size_t>(s)];
        }
        return errs;
    }

    uint32_t finish() const {
        uint32_t bits = 0;
        int s = 0;
        for (int n = 25; n >= 1; --n) {
            int b = bit_[static_cast<size_t>(n)][static_cast<size_t>(s)];
            if (n <= 20) {
                bits = (bits >> 1) | (b ? (1u << 19) : 0u);
            }
            s = bk_[static_cast<size_t>(n)][static_cast<size_t>(s)];
        }
        return bits;
    }

private:
    std::array<std::array<double, 32>, 26> pb_{};
    std::array<std::array<int, 32>, 26> bk_{};
    std::array<std::array<int, 32>, 26> bit_{};
    std::array<int, 25> hard_{};
};

class FirComplex {
public:
    void design_lowpass(int taps, double cutoff_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(static_cast<size_t>(taps_), 0.0f);
        hist_.assign(static_cast<size_t>(taps_), Complex(0.0f, 0.0f));
        pos_ = 0;
        double fc = std::clamp(cutoff_hz / fs, 0.001, 0.48);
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

    void design_rrc(int taps, double alpha, double sps) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(static_cast<size_t>(taps_), 0.0f);
        hist_.assign(static_cast<size_t>(taps_), Complex(0.0f, 0.0f));
        pos_ = 0;
        int mid = (taps_ - 1) / 2;
        double sum = 0.0;
        for (int i = 0; i < taps_; ++i) {
            double t = static_cast<double>(i - mid) / sps;
            double v = 0.0;
            if (std::abs(t) < 1e-8) {
                v = 1.0 - alpha + 4.0 * alpha / M_PI;
            } else if (std::abs(std::abs(4.0 * alpha * t) - 1.0) < 1e-6) {
                double a1 = (1.0 + 2.0 / M_PI) * std::sin(M_PI / (4.0 * alpha));
                double a2 = (1.0 - 2.0 / M_PI) * std::cos(M_PI / (4.0 * alpha));
                v = (alpha / std::sqrt(2.0)) * (a1 + a2);
            } else {
                double num = std::sin(M_PI * t * (1.0 - alpha)) + 4.0 * alpha * t * std::cos(M_PI * t * (1.0 + alpha));
                double den = M_PI * t * (1.0 - (4.0 * alpha * t) * (4.0 * alpha * t));
                v = num / den;
            }
            coeffs_[static_cast<size_t>(i)] = static_cast<float>(v);
            sum += v;
        }
        if (sum > 0.0) {
            for (float &c : coeffs_) c = static_cast<float>(c / sum);
        }
    }

    void reset() {
        std::fill(hist_.begin(), hist_.end(), Complex(0.0f, 0.0f));
        pos_ = 0;
    }

    inline void push(const Complex &x) {
        hist_[static_cast<size_t>(pos_)] = x;
        if (++pos_ >= taps_) pos_ = 0;
    }

    inline Complex compute() const {
        Complex acc(0.0f, 0.0f);
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[static_cast<size_t>(idx)] * coeffs_[static_cast<size_t>(k)];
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

struct Vdl2Channel {
    uint32_t freq_hz = 136975000;
    double if_hz = 0.0;
    Complex nco_osc = Complex(1.0f, 0.0f);
    Complex nco_step = Complex(1.0f, 0.0f);
    int nco_renorm = 0;
    FirComplex stage1_lpf; // 1.05 MHz -> 210 kHz (decim 5)
    FirComplex rrc_lpf;    // 210 kHz -> 105 kHz (decim 2, 10 sps)
    int decim1 = 0;
    int decim2 = 0;
    int decim1_factor = 5;

    std::array<Complex, RING_SIZE> ring{};
    int ring_pos = 0;

    enum class State { WSYNC, TRACK_PEAK, GETHEAD, GETDATA, GETFEC };
    State state = State::WSYNC;

    // UW burst detection
    bool tracking_peak = false;
    float best_metric = 0.0f;
    Complex best_corr = Complex(0.0f, 0.0f);
    int best_ring_pos = 0;
    int peak_wait = 0;
    int cooloff = 0;

    // Symbol demodulation
    int sym_wait = 0;
    Complex prev_sym = Complex(1.0f, 0.0f);
    double cfo_rad_sym = 0.0;
    float burst_ppm = 0.0f;
    float burst_rssi_dbfs = -90.0f;

    // Scrambler + Header FEC + Block assembly
    uint32_t lfsr = 0x4D4Bu;
    HeaderFecDecoder hdr_fec;
    int nbits = 0;
    int hdr_res_errs = 0;
    int warmup = UW_LEN * SPS + 20;
    uint8_t cur_byte = 0;
    int nbrow = 0;
    int fec_nbrow = 0;
    int nlbyte = 0;
    int fec_nlbyte = 0;
    int nrow = 0;
    int nbyte = 0;
    std::array<std::array<uint8_t, RS_N>, MAX_RS_ROWS> rs_blocks{};

    // Telemetry
    float pwr_ema = 1e-6f;
    float noise_pwr_ema = 1e-7f;
    float rssi_dbfs = -90.0f;
    uint64_t frames_ok = 0;
    uint64_t crc_bad = 0;
    uint64_t rs_corrected = 0;

    // Precomputed conjugates of UW phase steps and octant angles
    std::array<Complex, UW_LEN - 1> uw_conj{};
    std::array<float, 8> oct_cos{};
    std::array<float, 8> oct_sin{};

    Vdl2Channel() {
        for (int k = 0; k < UW_LEN - 1; ++k) {
            double ang = static_cast<double>(UW_DPHI[k]) * (M_PI / 4.0);
            uw_conj[static_cast<size_t>(k)] = Complex(static_cast<float>(std::cos(ang)),
                                                        static_cast<float>(-std::sin(ang)));
        }
        for (int o = 0; o < 8; ++o) {
            double ang = static_cast<double>(o) * (M_PI / 4.0);
            oct_cos[static_cast<size_t>(o)] = static_cast<float>(std::cos(ang));
            oct_sin[static_cast<size_t>(o)] = static_cast<float>(std::sin(ang));
        }
    }

    void configure(double in_fs, uint32_t f_hz, double offset_hz) {
        freq_hz = f_hz;
        if_hz = offset_hz;
        double dphi = TWO_PI * (-if_hz) / in_fs;
        nco_step = Complex(static_cast<float>(std::cos(dphi)), static_cast<float>(std::sin(dphi)));
        decim1_factor = std::max(1, static_cast<int>(std::llround(in_fs / INTERM_FS)));
        stage1_lpf.design_lowpass(47, 45000.0, in_fs);
        rrc_lpf.design_rrc(81, 0.6, INTERM_FS / SYM_RATE);
        reset();
    }

    void reset() {
        nco_osc = Complex(1.0f, 0.0f);
        nco_renorm = 0;
        stage1_lpf.reset();
        rrc_lpf.reset();
        decim1 = 0;
        decim2 = 0;
        ring.fill(Complex(0.0f, 0.0f));
        ring_pos = 0;
        state = State::WSYNC;
        tracking_peak = false;
        best_metric = 0.0f;
        best_corr = Complex(0.0f, 0.0f);
        best_ring_pos = 0;
        peak_wait = 0;
        cooloff = 0;
        sym_wait = 0;
        prev_sym = Complex(1.0f, 0.0f);
        cfo_rad_sym = 0.0;
        burst_ppm = 0.0f;
        burst_rssi_dbfs = -90.0f;
        noise_pwr_ema = 0.0f;
        hdr_res_errs = 0;
        warmup = UW_LEN * SPS + 20;
        lfsr = 0x4D4Bu;
        nbits = 0;
        cur_byte = 0;
        nbrow = nlbyte = fec_nlbyte = nrow = nbyte = 0;
    }

    inline float descramble(float v) {
        uint32_t b = (lfsr ^ (lfsr >> 14)) & 1u;
        lfsr = ((lfsr << 1) | b) & 0x7FFFu;
        return b ? (1.0f - v) : v;
    }

    template <typename EmitFn>
    void decode_block(const RsDecoder &rs, EmitFn &&emit) {
        // Apply RS(255, 249) per row with ICAO shortened-block erasures
        int row_bytes[MAX_RS_ROWS];
        for (int r = 0; r < nbrow; ++r) {
            auto &blk = rs_blocks[static_cast<size_t>(r)];
            int by = (r == nbrow - 1) ? nlbyte : RS_K;
            row_bytes[r] = by;
            if (by <= 2) {
                continue;
            }
            int eras[6];
            int n_eras = 0;
            if (r == nbrow - 1) {
                if (by <= 30) {
                    n_eras = 4;
                    eras[0] = 251; eras[1] = 252; eras[2] = 253; eras[3] = 254;
                } else if (by <= 67) {
                    n_eras = 2;
                    eras[0] = 253; eras[1] = 254;
                }
            }
            int corr = rs.decode(blk.data(), eras, n_eras);
            if (corr > 0) {
                rs_corrected += static_cast<uint64_t>(corr);
            }
        }

        // HDLC bit-unstuffing across all rows
        std::vector<uint8_t> hdata;
        hdata.reserve(static_cast<size_t>(nbrow * RS_K));
        bool in_frame = false;
        int ones = 0;
        uint8_t byte_acc = 0;
        int bit_acc = 0;
        bool aborted = false;

        for (int r = 0; r < nbrow; ++r) {
            const auto &blk = rs_blocks[static_cast<size_t>(r)];
            int by = row_bytes[r];
            for (int i = 0; i < by; ++i) {
                uint8_t oct = blk[static_cast<size_t>(i)];
                for (int b = 0; b < 8; ++b) {
                    int bit = (oct >> b) & 1;
                    if (bit) {
                        ones++;
                        if (ones == 7) {
                            // HDLC abort
                            aborted = true;
                            in_frame = false;
                            hdata.clear();
                            bit_acc = 0;
                            byte_acc = 0;
                            continue;
                        }
                    } else {
                        if (ones == 5) {
                            // Stuffed 0
                            ones = 0;
                            continue;
                        }
                        if (ones == 6) {
                            // HDLC Flag 0x7E (0 + six 1s were shifted in; trailing 0 closes flag)
                            ones = 0;
                            aborted = false;
                            if (in_frame && hdata.size() >= 11 && bit_acc == 7) {
                                uint16_t crc = hdlc_crc16(hdata.data(), hdata.size());
                                if (crc == 0xF0B8u) {
                                    frames_ok++;
                                    emit(hdata.data(), static_cast<int>(hdata.size() - 2),
                                         freq_hz, burst_rssi_dbfs, burst_ppm);
                                } else {
                                    crc_bad++;
                                }
                            }
                            in_frame = true;
                            hdata.clear();
                            bit_acc = 0;
                            byte_acc = 0;
                            continue;
                        }
                        ones = 0;
                    }

                    if (!in_frame || aborted) continue;
                    byte_acc = static_cast<uint8_t>((byte_acc >> 1) | (bit ? 0x80u : 0x00u));
                    if (++bit_acc == 8) {
                        hdata.push_back(byte_acc);
                        byte_acc = 0;
                        bit_acc = 0;
                        if (hdata.size() > 4096) {
                            in_frame = false;
                            hdata.clear();
                        }
                    }
                }
            }
        }
    }

    template <typename EmitFn>
    void push_bit(float soft_val, const RsDecoder &rs, EmitFn &&emit) {
        float v = descramble(soft_val);
        switch (state) {
        case State::GETHEAD: {
            hdr_fec.add(nbits < 3 ? 0.0f : v, nbits);
            if (nbits < 3 && v > 0.5f) hdr_res_errs++;
            if (++nbits < 25) return;

            uint32_t raw_hdr = hdr_fec.finish();
            if (hdr_fec.mismatch_count() + hdr_res_errs > 3) {
                state = State::WSYNC;
                return;
            }
            uint32_t len_bits = reverse_bits(raw_hdr & 0x1FFFFu, 17);
            if (len_bits < 12 * 8 || len_bits > MAX_RS_ROWS * RS_K * 8) {
                state = State::WSYNC;
                return;
            }
            nbrow = static_cast<int>(len_bits / (RS_K * 8) + 1);
            nlbyte = static_cast<int>((len_bits % (RS_K * 8) + 7) / 8);
            if (nbrow > MAX_RS_ROWS) {
                state = State::WSYNC;
                return;
            }
            for (int r = 0; r < nbrow; ++r) {
                rs_blocks[static_cast<size_t>(r)].fill(0);
            }
            state = State::GETDATA;
            nrow = 0;
            nbyte = 0;
            nbits = 0;
            cur_byte = 0;
            return;
        }
        case State::GETDATA: {
            if (v > 0.5f) {
                cur_byte |= static_cast<uint8_t>(1u << nbits);
            }
            if (++nbits < 8) return;

            rs_blocks[static_cast<size_t>(nrow)][static_cast<size_t>(nbyte)] = cur_byte;
            nbits = 0;
            cur_byte = 0;
            nrow++;
            if (nrow == nbrow) {
                nrow = 0;
                nbyte++;
            }
            while (nrow == nbrow - 1 && nbyte >= nlbyte && nbyte < RS_K) {
                rs_blocks[static_cast<size_t>(nrow)][static_cast<size_t>(nbyte)] = 0;
                nrow = 0;
                nbyte++;
            }
            if (nbyte >= RS_K) {
                state = State::GETFEC;
                nrow = 0;
                nbyte = 0;
                fec_nbrow = nbrow;
                if (nlbyte <= 2) {
                    fec_nbrow = nbrow - 1;
                    fec_nlbyte = 6;
                    if (fec_nbrow <= 0) {
                        decode_block(rs, emit);
                        state = State::WSYNC;
                        cooloff = SPS * 4;
                        return;
                    }
                } else if (nlbyte <= 30) {
                    fec_nlbyte = 2;
                } else if (nlbyte <= 67) {
                    fec_nlbyte = 4;
                } else {
                    fec_nlbyte = 6;
                }
            }
            return;
        }
        case State::GETFEC: {
            if (v > 0.5f) {
                cur_byte |= static_cast<uint8_t>(1u << nbits);
            }
            if (++nbits < 8) return;

            rs_blocks[static_cast<size_t>(nrow)][static_cast<size_t>(RS_K + nbyte)] = cur_byte;
            nbits = 0;
            cur_byte = 0;
            nrow++;
            if (nrow == fec_nbrow) {
                nrow = 0;
                nbyte++;
            }
            while (nrow == fec_nbrow - 1 && nbyte >= fec_nlbyte && nbyte < RS_NROOTS) {
                rs_blocks[static_cast<size_t>(nrow)][static_cast<size_t>(RS_K + nbyte)] = 0;
                nrow = 0;
                nbyte++;
            }
            if (nbyte >= RS_NROOTS) {
                decode_block(rs, emit);
                state = State::WSYNC;
                cooloff = SPS * 4;
            }
            return;
        }
        default:
            state = State::WSYNC;
            break;
        }
    }

    template <typename EmitFn>
    void feed_sym(const Complex &z, const RsDecoder &rs, EmitFn &&emit) {
        Complex cfo_derot(static_cast<float>(std::cos(-cfo_rad_sym)),
                          static_cast<float>(std::sin(-cfo_rad_sym)));
        Complex diff = z * std::conj(prev_sym) * cfo_derot;
        prev_sym = z;

        float mag = std::abs(diff);
        if (mag < 1e-9f) {
            for (int k = 0; k < 3; ++k) push_bit(0.5f, rs, emit);
            return;
        }
        float ux = diff.real() / mag;
        float uy = diff.imag() / mag;

        double phi = std::atan2(uy, ux);
        if (phi < 0.0) phi += TWO_PI;
        int oct = static_cast<int>(std::llround(phi / (M_PI / 4.0))) & 7;
        double err = wrap_pi(phi - static_cast<double>(oct) * (M_PI / 4.0));
        cfo_rad_sym += 0.025 * err;

        // Soft bit probabilities from octant likelihoods
        float w[8];
        float wsum = 0.0f;
        constexpr float KAPPA = 3.5f;
        for (int o = 0; o < 8; ++o) {
            float c = ux * oct_cos[static_cast<size_t>(o)] + uy * oct_sin[static_cast<size_t>(o)];
            w[o] = std::exp(KAPPA * (c - 1.0f));
            wsum += w[o];
        }
        float p_msb = 0.0f, p_mid = 0.0f, p_lsb = 0.0f;
        for (int o = 0; o < 8; ++o) {
            uint8_t g = OCT_TO_GRAY[o];
            if (g & 0b100) p_msb += w[o];
            if (g & 0b010) p_mid += w[o];
            if (g & 0b001) p_lsb += w[o];
        }
        float inv_sum = (wsum > 1e-9f) ? (1.0f / wsum) : 0.0f;
        // ICAO Annex 10 Vol III transmits D8PSK Gray triplet MSB-first
        push_bit(p_msb * inv_sum, rs, emit);
        push_bit(p_mid * inv_sum, rs, emit);
        push_bit(p_lsb * inv_sum, rs, emit);
    }

    template <typename EmitFn>
    void feed_105k(const Complex &z, const RsDecoder &rs, EmitFn &&emit) {
        float pwr = std::norm(z);
        pwr_ema += 0.005f * (pwr - pwr_ema);
        rssi_dbfs = 10.0f * std::log10(std::max(pwr_ema, 1e-10f));

        int cur_idx = ring_pos;
        ring[static_cast<size_t>(cur_idx)] = z;
        ring_pos = (ring_pos + 1) & RING_MASK;

        if (warmup > 0) {
            warmup--;
            noise_pwr_ema = (noise_pwr_ema == 0.0f) ? pwr : (noise_pwr_ema + 0.05f * (pwr - noise_pwr_ema));
            return;
        }

        if (cooloff > 0) {
            cooloff--;
            return;
        }

        if (state == State::WSYNC || state == State::TRACK_PEAK) {
            // Unit-phasor differential correlation over 16-symbol Unique Word
            Complex corr(0.0f, 0.0f);
            float norm_acc = 0.0f;
            float pwr_acc = 0.0f;
            for (int k = 0; k < UW_LEN - 1; ++k) {
                int i1 = (cur_idx - (UW_LEN - 2 - k) * SPS) & RING_MASK;
                int i0 = (cur_idx - (UW_LEN - 1 - k) * SPS) & RING_MASK;
                const Complex &s1 = ring[static_cast<size_t>(i1)];
                const Complex &s0 = ring[static_cast<size_t>(i0)];
                Complex d = s1 * std::conj(s0);
                float dm = std::abs(d);
                if (dm > 1e-12f) {
                    corr += (d / dm) * uw_conj[static_cast<size_t>(k)];
                }
                norm_acc += dm;
                pwr_acc += std::norm(s1);
            }
            float metric = (norm_acc > 1e-8f) ? (std::abs(corr) / static_cast<float>(UW_LEN - 1)) : 0.0f;

            if (state == State::WSYNC) {
                if (noise_pwr_ema <= 0.0f) {
                    noise_pwr_ema = pwr;
                } else if (pwr < noise_pwr_ema * 4.0f) {
                    noise_pwr_ema += 0.001f * (pwr - noise_pwr_ema);
                } else {
                    noise_pwr_ema += 0.00005f * (std::min(pwr, noise_pwr_ema * 8.0f) - noise_pwr_ema);
                }
                float avg_uw_pwr = pwr_acc / static_cast<float>(UW_LEN - 1);
                bool strong_enough = (norm_acc > 1e-7f) && (avg_uw_pwr > noise_pwr_ema * 2.5f);
                if (metric > 0.68f && strong_enough) {
                    state = State::TRACK_PEAK;
                    best_metric = metric;
                    best_corr = corr;
                    best_ring_pos = cur_idx;
                    peak_wait = 8;
                    burst_rssi_dbfs = 10.0f * std::log10(std::max(avg_uw_pwr, 1e-10f));
                }
            } else {
                if (metric > best_metric) {
                    best_metric = metric;
                    best_corr = corr;
                    best_ring_pos = cur_idx;
                    burst_rssi_dbfs = 10.0f * std::log10(std::max(pwr_acc / static_cast<float>(UW_LEN - 1), 1e-10f));
                }
                if (--peak_wait <= 0) {
                    // Lock onto best peak sample
                    cfo_rad_sym = std::atan2(best_corr.imag(), best_corr.real());
                    burst_ppm = static_cast<float>(cfo_rad_sym * SYM_RATE / (TWO_PI * static_cast<double>(freq_hz)) * 1e6);
                    prev_sym = ring[static_cast<size_t>(best_ring_pos)];
                    int age = (cur_idx - best_ring_pos) & RING_MASK;
                    sym_wait = SPS - age;
                    lfsr = 0x4D4Bu;
                    hdr_fec.init();
                    hdr_res_errs = 0;
                    nbits = 0;
                    cur_byte = 0;
                    state = State::GETHEAD;
                    if (sym_wait <= 0) {
                        // Catch up immediately on buffered sample(s)
                        int step = age - SPS;
                        int replay_idx = (best_ring_pos + SPS) & RING_MASK;
                        sym_wait = SPS - step;
                        feed_sym(ring[static_cast<size_t>(replay_idx)], rs, emit);
                    }
                }
            }
            return;
        }

        if (--sym_wait <= 0) {
            sym_wait = SPS;
            feed_sym(z, rs, emit);
        }
    }
};

} // namespace

struct Vdl2DemodContext {
    std::mutex mutex;
    double in_fs = 1050000.0;
    uint32_t center_freq_hz = 136800000;
    int num_chans = 0;
    std::array<Vdl2Channel, MAX_CHANS> chans{};
    RsDecoder rs;
    Vdl2FrameCallback cb = nullptr;
    void *ud = nullptr;

    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    int spec_pos = 0;
    int spec_counter = 0;
    Complex spec_osc = Complex(1.0f, 0.0f);
    Complex spec_step = Complex(1.0f, 0.0f);
    int spec_renorm = 0;
    double spec_if_hz = 175000.0;
    FirComplex spec_lpf;
    int spec_decim = 0;
    int spec_decim_factor = 5;
    float snr_db = 0.0f;

    Vdl2DemodContext() {
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        uint32_t defaults[4] = {136650000, 136800000, 136875000, 136975000};
        configure(1050000.0, 136800000, defaults, 4);
    }

    ~Vdl2DemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(double fs, uint32_t center_hz, const uint32_t *freqs, int n) {
        in_fs = fs > 100000.0 ? fs : 1050000.0;
        center_freq_hz = center_hz;
        num_chans = std::clamp(n, 0, MAX_CHANS);
        for (int i = 0; i < num_chans; ++i) {
            double off = static_cast<double>(freqs[i]) - static_cast<double>(center_hz);
            chans[static_cast<size_t>(i)].configure(in_fs, freqs[i], off);
        }
        spec_decim_factor = std::max(1, static_cast<int>(std::llround(in_fs / INTERM_FS)));
        spec_lpf.design_lowpass(31, 95000.0, in_fs);
        if (num_chans >= 1) {
            // Center spectrum on the highest (primary 136.975 MHz) channel
            spec_if_hz = static_cast<double>(freqs[num_chans - 1]) - static_cast<double>(center_hz);
        } else {
            spec_if_hz = 0.0;
        }
        spec_decim = 0;
        spec_osc = Complex(1.0f, 0.0f);
        spec_renorm = 0;
        double spec_dphi = TWO_PI * (-spec_if_hz) / in_fs;
        spec_step = Complex(static_cast<float>(std::cos(spec_dphi)), static_cast<float>(std::sin(spec_dphi)));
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
        float noise = 0.0f, peak = -120.0f;
        for (int i = 0; i < SPEC_FFT; ++i) {
            int src = (i + HALF) & (SPEC_FFT - 1);
            float p = (fft_re[static_cast<size_t>(src)] * fft_re[static_cast<size_t>(src)] +
                       fft_im[static_cast<size_t>(src)] * fft_im[static_cast<size_t>(src)]) / (SPEC_FFT * SPEC_FFT);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.70f * spec_db[static_cast<size_t>(i)] + 0.30f * db;
            if (spec_db[static_cast<size_t>(i)] > peak) peak = spec_db[static_cast<size_t>(i)];
            if (i < 48 || i >= SPEC_FFT - 48) noise += spec_db[static_cast<size_t>(i)];
        }
        snr_db = std::max(0.0f, peak - noise / 96.0f);
    }
};

extern "C" {

Vdl2DemodContext *vdl2_demod_create(void) {
    return new Vdl2DemodContext();
}

void vdl2_demod_destroy(Vdl2DemodContext *ctx) {
    delete ctx;
}

void vdl2_demod_reset(Vdl2DemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (int i = 0; i < ctx->num_chans; ++i) {
        auto &ch = ctx->chans[static_cast<size_t>(i)];
        ch.reset();
        ch.frames_ok = 0;
        ch.crc_bad = 0;
        ch.rs_corrected = 0;
    }
}

void vdl2_demod_configure(
    Vdl2DemodContext *ctx,
    double sample_rate_hz,
    uint32_t center_freq_hz,
    const uint32_t *chan_freqs_hz,
    int num_chans
) {
    if (!ctx || !chan_freqs_hz) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, center_freq_hz, chan_freqs_hz, num_chans);
}

void vdl2_demod_set_callback(Vdl2DemodContext *ctx, Vdl2FrameCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void vdl2_demod_feed_iq_u8(Vdl2DemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n = byte_len / 2;
    constexpr float SCALE = 1.0f / 127.5f;

    auto emit = [ctx](const uint8_t *bytes, int len, uint32_t freq, float rssi, float ppm) {
        if (ctx->cb) ctx->cb(bytes, len, freq, rssi, ppm, ctx->ud);
    };

    for (size_t i = 0; i < n; ++i) {
        Complex s((static_cast<float>(iq[2 * i]) - 127.5f) * SCALE,
                  (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE);

        for (int c = 0; c < ctx->num_chans; ++c) {
            Vdl2Channel &ch = ctx->chans[static_cast<size_t>(c)];
            ch.nco_osc *= ch.nco_step;
            if (++ch.nco_renorm >= 1024) {
                ch.nco_renorm = 0;
                float inv_m = 1.0f / std::max(std::abs(ch.nco_osc), 1e-12f);
                ch.nco_osc *= inv_m;
            }
            ch.stage1_lpf.push(s * ch.nco_osc);
            if (++ch.decim1 >= ch.decim1_factor) {
                ch.decim1 = 0;
                Complex dec1 = ch.stage1_lpf.compute();
                ch.rrc_lpf.push(dec1);
                if (++ch.decim2 >= 2) {
                    ch.decim2 = 0;
                    Complex sym = ch.rrc_lpf.compute();
                    ch.feed_105k(sym, ctx->rs, emit);
                }
            }
        }

        ctx->spec_osc *= ctx->spec_step;
        if (++ctx->spec_renorm >= 1024) {
            ctx->spec_renorm = 0;
            float inv_m = 1.0f / std::max(std::abs(ctx->spec_osc), 1e-12f);
            ctx->spec_osc *= inv_m;
        }
        ctx->spec_lpf.push(s * ctx->spec_osc);
        if (++ctx->spec_decim >= ctx->spec_decim_factor) {
            ctx->spec_decim = 0;
            ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = ctx->spec_lpf.compute();
            ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
            if (++ctx->spec_counter >= 5250) {
                ctx->spec_counter = 0;
                ctx->update_spectrum();
            }
        }
    }
}

void vdl2_demod_get_status(Vdl2DemodContext *ctx, Vdl2Status *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->num_channels = ctx->num_chans;
    float best = -90.0f;
    for (int i = 0; i < ctx->num_chans; ++i) {
        const auto &c = ctx->chans[static_cast<size_t>(i)];
        out->frames_ok += c.frames_ok;
        out->crc_failures += c.crc_bad;
        out->rs_corrected += c.rs_corrected;
        if (i < 4) out->chan_ok[i] = c.frames_ok;
        if (c.rssi_dbfs > best) best = c.rssi_dbfs;
    }
    out->signal_dbfs = best;
    out->snr_db = ctx->snr_db;
}

void vdl2_demod_get_spectrum(Vdl2DemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int n = std::min(bins, SPEC_FFT);
    std::memcpy(out_db, ctx->spec_db.data(), static_cast<size_t>(n) * sizeof(float));
}

} // extern "C"
