#include "include/dv_c4fm_demod.h"
#include "include/mbe_loader.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <complex>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

using Complex = std::complex<float>;
constexpr double TWO_PI = 6.28318530717958647692;
constexpr double INTERM_FS = 256000.0;
constexpr double SYMBOL_FS = 48000.0; // exact 10.0 samples/symbol @ 4800 baud
constexpr int DIGITAL_HOLD_SAMPLES = 48000; // ~1.0 s hold in AUTO mode

// D-STAR constants
constexpr uint16_t DSTAR_FRAME_SYNC = 0x7650u;
constexpr uint8_t DSTAR_SYNC_B0 = 0x55u;
constexpr uint8_t DSTAR_SYNC_B1 = 0x2Du;
constexpr uint8_t DSTAR_SYNC_B2 = 0x16u;
constexpr uint8_t DSTAR_SCRAMBLE[3] = {0x70u, 0x4Fu, 0x93u};

static constexpr uint32_t build_dstar_data_sync_lsb() {
    uint32_t p = 0;
    const uint8_t b[3] = {DSTAR_SYNC_B0, DSTAR_SYNC_B1, DSTAR_SYNC_B2};
    for (int i = 0; i < 3; ++i) {
        for (int bit = 0; bit < 8; ++bit) {
            p = (p << 1) | ((b[i] >> bit) & 1u);
        }
    }
    return p;
}
constexpr uint32_t DSTAR_DATA_SYNC_24 = build_dstar_data_sync_lsb();

// YSF (C4FM) constants
// 40-bit Frame Sync: 0xD471C9634D
constexpr uint64_t YSF_FRAME_SYNC_40 = 0xD471C9634DULL;
constexpr uint64_t YSF_SYNC_MASK_40  = 0xFFFFFFFFFFULL;

// YSF PN9 whitening sequence (x^9 + x^5 + 1, seed 0x1C9)
constexpr uint8_t YSF_WHITENING[20] = {
    0x93, 0xD7, 0x51, 0x21, 0x9C, 0x2F, 0x6C, 0xD0,
    0xEF, 0x0F, 0xF8, 0x3D, 0xF1, 0x73, 0x20, 0x94,
    0xED, 0x1E, 0x7C, 0xD8
};

// Standard extended Golay(24,12) parity matrix rows (MMDVM / P25 / YSF convention)
constexpr uint16_t GOLAY_P[12] = {
    0x8ED, 0x1BB, 0x375, 0x6E9,
    0xFD1, 0xF83, 0xF05, 0xE09,
    0xC11, 0x823, 0x047, 0x08F
};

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

    inline T process(const T &x) {
        hist_[static_cast<size_t>(pos_)] = x;
        if (++pos_ >= taps_) pos_ = 0;
        T acc{};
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
    std::vector<T> hist_;
    int pos_ = 0;
};

static inline int popcount32(uint32_t x) { return __builtin_popcount(x); }
static inline int popcount64(uint64_t x) { return __builtin_popcountll(x); }

static void copy_trimmed_ascii(char *dst, size_t dst_size, const uint8_t *src, size_t n) {
    size_t out_n = std::min(n, dst_size - 1);
    for (size_t i = 0; i < out_n; ++i) {
        uint8_t c = src[i];
        dst[i] = (c >= 0x20 && c <= 0x7E) ? static_cast<char>(c) : ' ';
    }
    while (out_n > 0 && dst[out_n - 1] == ' ') out_n--;
    dst[out_n] = '\0';
}

// D-STAR CRC-16 (poly 0x8408, init 0xFFFF, xor 0xFFFF)
static uint16_t dstar_crc16(const uint8_t *data, size_t len) {
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        for (int b = 0; b < 8; ++b) {
            crc = (crc & 1u) ? static_cast<uint16_t>((crc >> 1) ^ 0x8408u) : static_cast<uint16_t>(crc >> 1);
        }
    }
    return static_cast<uint16_t>(crc ^ 0xFFFFu);
}

// YSF CRC-16-CCITT (poly 0x1021, init 0xFFFF, final xor 0xFFFF, MSB-first)
static uint16_t ysf_crc16(const uint8_t *data, size_t len) {
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= static_cast<uint16_t>(data[i]) << 8;
        for (int b = 0; b < 8; ++b) {
            if (crc & 0x8000u) crc = static_cast<uint16_t>((crc << 1) ^ 0x1021u);
            else crc = static_cast<uint16_t>(crc << 1);
        }
    }
    return static_cast<uint16_t>(crc ^ 0xFFFFu);
}

static bool ysf_check_crc(const uint8_t *bytes, size_t data_len) {
    uint16_t calc = ysf_crc16(bytes, data_len);
    uint16_t rx = static_cast<uint16_t>((bytes[data_len] << 8) | bytes[data_len + 1]);
    return calc == rx;
}

// Extended Golay(24,12) encode (data in high 12 bits [23:12], parity in low 12 bits [11:0])
static uint32_t golay24_encode(uint16_t data12) {
    uint16_t p = 0;
    for (int i = 0; i < 12; ++i) {
        if (data12 & (1u << (11 - i))) p ^= GOLAY_P[i];
    }
    return (static_cast<uint32_t>(data12 & 0xFFFu) << 12) | p;
}

// Fast Golay(24,12) decode (corrects up to 3 bit errors)
static bool golay24_decode(uint32_t cw24, uint16_t &data12_out) {
    uint16_t d = static_cast<uint16_t>((cw24 >> 12) & 0xFFFu);
    uint16_t p = static_cast<uint16_t>(cw24 & 0xFFFu);
    uint16_t s = 0;
    for (int i = 0; i < 12; ++i) {
        if (d & (1u << (11 - i))) s ^= GOLAY_P[i];
    }
    s ^= p;
    if (popcount32(s) <= 3) {
        data12_out = d;
        return true;
    }
    // Single error in data + <=2 in parity
    for (int i = 0; i < 12; ++i) {
        uint16_t s1 = s ^ GOLAY_P[i];
        if (popcount32(s1) <= 2) {
            data12_out = static_cast<uint16_t>(d ^ (1u << (11 - i)));
            return true;
        }
    }
    // Two errors in data + <=1 in parity
    for (int i = 0; i < 12; ++i) {
        for (int j = i + 1; j < 12; ++j) {
            uint16_t s2 = s ^ GOLAY_P[i] ^ GOLAY_P[j];
            if (popcount32(s2) <= 1) {
                data12_out = static_cast<uint16_t>(d ^ (1u << (11 - i)) ^ (1u << (11 - j)));
                return true;
            }
        }
    }
    // Three errors in data + 0 in parity
    for (int i = 0; i < 12; ++i) {
        for (int j = i + 1; j < 12; ++j) {
            uint16_t s2 = s ^ GOLAY_P[i] ^ GOLAY_P[j];
            for (int k = j + 1; k < 12; ++k) {
                if (s2 == GOLAY_P[k]) {
                    data12_out = static_cast<uint16_t>(d ^ (1u << (11 - i)) ^ (1u << (11 - j)) ^ (1u << (11 - k)));
                    return true;
                }
            }
        }
    }
    return false;
}

// D-STAR K=3 soft Viterbi (G1 = 1 + D + D^2, G2 = 1 + D^2)
static void viterbi_decode_dstar_header(const float coded_soft[660], uint8_t out_bytes[41]) {
    constexpr int NUM_STEPS = 330;
    constexpr int NUM_STATES = 4;
    std::array<float, NUM_STATES> pm{}, next_pm{};
    pm.fill(-1e9f);
    pm[0] = 0.0f;
    uint8_t tb[NUM_STEPS][NUM_STATES]{};

    for (int t = 0; t < NUM_STEPS; ++t) {
        float s0 = coded_soft[t * 2];
        float s1 = coded_soft[t * 2 + 1];
        next_pm.fill(-1e9f);
        for (int st = 0; st < NUM_STATES; ++st) {
            if (pm[static_cast<size_t>(st)] < -1e8f) continue;
            int d1 = st & 1;
            int d2 = (st >> 1) & 1;
            int max_b = (t >= 328) ? 0 : 1;
            for (int b = 0; b <= max_b; ++b) {
                int p1 = b ^ d1 ^ d2;
                int p2 = b ^ d2;
                float m = (p1 ? s0 : -s0) + (p2 ? s1 : -s1);
                int nst = ((st << 1) | b) & 3;
                float cand = pm[static_cast<size_t>(st)] + m;
                if (cand > next_pm[static_cast<size_t>(nst)]) {
                    next_pm[static_cast<size_t>(nst)] = cand;
                    tb[t][nst] = static_cast<uint8_t>((st << 1) | b);
                }
            }
        }
        pm = next_pm;
    }

    int st = 0;
    std::array<uint8_t, NUM_STEPS> bits{};
    for (int t = NUM_STEPS - 1; t >= 0; --t) {
        uint8_t e = tb[t][st];
        bits[static_cast<size_t>(t)] = e & 1u;
        st = (e >> 1) & 3;
    }
    std::memset(out_bytes, 0, 41);
    for (int i = 0; i < 328; ++i) {
        if (bits[static_cast<size_t>(i)]) out_bytes[i / 8] |= static_cast<uint8_t>(1u << (i % 8));
    }
}

// YSF K=5 rate-1/2 soft Viterbi (G1 = 031 = 0x19 = 1+D^3+D^4, G2 = 027 = 0x17 = 1+D^2+D^3+D^4)
// Decodes 2*num_steps soft bits -> num_data_bits (num_steps = num_data_bits + 4 tail zeros)
static void viterbi_decode_ysf(const float *coded_soft, int num_steps, uint8_t *out_bytes, int out_bytes_len) {
    constexpr int NUM_STATES = 16;
    std::array<float, NUM_STATES> pm{}, next_pm{};
    pm.fill(-1e9f);
    pm[0] = 0.0f;
    std::vector<std::array<uint8_t, NUM_STATES>> tb(static_cast<size_t>(num_steps));

    for (int t = 0; t < num_steps; ++t) {
        float s0 = coded_soft[t * 2];
        float s1 = coded_soft[t * 2 + 1];
        next_pm.fill(-1e9f);
        int max_b = (t >= num_steps - 4) ? 0 : 1;
        for (int st = 0; st < NUM_STATES; ++st) {
            if (pm[static_cast<size_t>(st)] < -1e8f) continue;
            for (int b = 0; b <= max_b; ++b) {
                // Shift register MSB-first: reg = (b << 4) | st
                // Wait: match standard MMDVM: s = (st << 1) | b; G1=0x19 (11001), G2=0x17 (10111)
                int reg = ((st << 1) | b) & 0x1Fu;
                int p1 = __builtin_popcount(static_cast<unsigned>(reg & 0x19)) & 1;
                int p2 = __builtin_popcount(static_cast<unsigned>(reg & 0x17)) & 1;
                float m = (p1 ? s0 : -s0) + (p2 ? s1 : -s1);
                int nst = reg & 0x0F;
                float cand = pm[static_cast<size_t>(st)] + m;
                if (cand > next_pm[static_cast<size_t>(nst)]) {
                    next_pm[static_cast<size_t>(nst)] = cand;
                    tb[static_cast<size_t>(t)][static_cast<size_t>(nst)] = static_cast<uint8_t>((st << 1) | b);
                }
            }
        }
        pm = next_pm;
    }

    int st = 0;
    std::vector<uint8_t> bits(static_cast<size_t>(num_steps), 0);
    for (int t = num_steps - 1; t >= 0; --t) {
        uint8_t e = tb[static_cast<size_t>(t)][static_cast<size_t>(st)];
        bits[static_cast<size_t>(t)] = e & 1u;
        st = (e >> 1) & 0x0F;
    }

    std::memset(out_bytes, 0, static_cast<size_t>(out_bytes_len));
    int total_bits = std::min(num_steps - 4, out_bytes_len * 8);
    for (int i = 0; i < total_bits; ++i) {
        if (bits[static_cast<size_t>(i)]) {
            out_bytes[i / 8] |= static_cast<uint8_t>(0x80u >> (i % 8));
        }
    }
}

static bool parse_dstar_header(const uint8_t hdr[41], float rssi, DprsHeaderInfo &out) {
    uint16_t calc = dstar_crc16(hdr, 39);
    uint16_t rx = static_cast<uint16_t>(hdr[39]) | (static_cast<uint16_t>(hdr[40]) << 8);
    if (calc != rx) return false;
    std::memset(&out, 0, sizeof(out));
    out.flags[0] = hdr[0];
    out.flags[1] = hdr[1];
    out.flags[2] = hdr[2];
    copy_trimmed_ascii(out.rpt2, sizeof(out.rpt2), hdr + 3, 8);
    copy_trimmed_ascii(out.rpt1, sizeof(out.rpt1), hdr + 11, 8);
    copy_trimmed_ascii(out.your_call, sizeof(out.your_call), hdr + 19, 8);
    copy_trimmed_ascii(out.my_call, sizeof(out.my_call), hdr + 27, 8);
    copy_trimmed_ascii(out.my_ext, sizeof(out.my_ext), hdr + 35, 4);
    out.rssi_dbfs = rssi;
    return true;
}

struct DstarBranch {
    float polarity = 1.0f;
    uint32_t sync_sr = 0;
    uint32_t sync24_sr = 0;
    int bits_seen = 0;
    bool collecting_hdr = false;
    std::array<float, 660> hdr_soft{};
    int hdr_pos = 0;

    bool dv_locked = false;
    int dv_bit_pos = 0;
    int dv_frame_idx = 0;
    int sync_misses = 0;
    uint8_t voice72[72]{};
    uint8_t cur_slow[3]{};
    bool have_first_slow = false;
    uint8_t mini[6]{};
    uint8_t msg20[20]{};
    uint8_t msg_mask = 0;
    uint8_t rep_hdr[41]{};
    int rep_pos = 0;

    uint64_t headers_ok = 0;
    uint64_t voice_frames = 0;

    void reset() {
        sync_sr = 0;
        sync24_sr = 0;
        bits_seen = 0;
        collecting_hdr = false;
        hdr_pos = 0;
        dv_locked = false;
        dv_bit_pos = 0;
        dv_frame_idx = 0;
        sync_misses = 0;
        have_first_slow = false;
        msg_mask = 0;
        rep_pos = 0;
    }

    int count_alt_bits_before_sync15() const {
        uint32_t pre = (sync_sr >> 15) & 0xFFFu;
        int alt = 0;
        for (int i = 0; i < 11; ++i) {
            if (((pre >> i) & 1u) != ((pre >> (i + 1)) & 1u)) alt++;
        }
        return alt;
    }

    template <typename HdrFn, typename SlowFn>
    void handle_mini_frame(float rssi, HdrFn &&on_hdr, SlowFn &&on_slow) {
        uint8_t type = mini[0] & 0xF0u;
        int n = std::min(5, static_cast<int>(mini[0] & 0x0Fu));
        if (type == 0x30u && n > 0) {
            on_slow(0, mini + 1, n);
        } else if (type == 0x40u) {
            int idx = mini[0] & 0x03u;
            std::memcpy(msg20 + idx * 5, mini + 1, 5);
            msg_mask |= static_cast<uint8_t>(1u << idx);
            if (msg_mask == 0x0Fu) {
                on_slow(1, msg20, 20);
                msg_mask = 0;
            }
        } else if (type == 0x50u && n > 0) {
            for (int i = 0; i < n && rep_pos < 41; ++i) rep_hdr[rep_pos++] = mini[1 + i];
            if (rep_pos >= 41) {
                DprsHeaderInfo info{};
                if (parse_dstar_header(rep_hdr, rssi, info)) {
                    headers_ok++;
                    on_hdr(info);
                }
                rep_pos = 0;
            }
        }
    }

    template <typename HdrFn, typename SlowFn, typename VoiceFn>
    void push_soft_bit(float raw_soft, float rssi, HdrFn &&on_hdr, SlowFn &&on_slow, VoiceFn &&on_voice) {
        float soft = std::clamp(raw_soft * polarity, -1.0f, 1.0f);
        uint32_t bit = (soft > 0.0f) ? 1u : 0u;
        sync_sr = (sync_sr << 1) | bit;
        sync24_sr = ((sync24_sr << 1) | bit) & 0xFFFFFFu;
        bits_seen++;

        if (collecting_hdr) {
            hdr_soft[static_cast<size_t>(hdr_pos++)] = soft;
            if (hdr_pos >= 660) {
                collecting_hdr = false;
                hdr_pos = 0;
                std::array<float, 660> descr{};
                uint8_t sr = 0x7Fu;
                for (int i = 0; i < 660; ++i) {
                    uint8_t fb = static_cast<uint8_t>(((sr >> 6) ^ (sr >> 3)) & 1u);
                    sr = static_cast<uint8_t>(((sr << 1) | fb) & 0x7Fu);
                    descr[static_cast<size_t>(i)] = fb ? -hdr_soft[static_cast<size_t>(i)] : hdr_soft[static_cast<size_t>(i)];
                }
                std::array<float, 660> coded{};
                for (int i = 0; i < 660; ++i) {
                    int r, c;
                    if (i < 336) { r = i / 28; c = i % 28; }
                    else { int k = i - 336; r = 12 + (k / 27); c = k % 27; }
                    coded[static_cast<size_t>(c * 24 + r)] = descr[static_cast<size_t>(i)];
                }
                uint8_t hdr_bytes[41]{};
                viterbi_decode_dstar_header(coded.data(), hdr_bytes);
                DprsHeaderInfo info{};
                if (parse_dstar_header(hdr_bytes, rssi, info)) {
                    headers_ok++;
                    on_hdr(info);
                    dv_locked = true;
                    dv_bit_pos = 0;
                    dv_frame_idx = 0;
                    sync_misses = 0;
                    have_first_slow = false;
                    msg_mask = 0;
                    rep_pos = 0;
                }
            }
            return;
        }

        if (dv_locked) {
            if (dv_bit_pos < 72) {
                voice72[dv_bit_pos] = static_cast<uint8_t>(bit);
            } else {
                int sbit = dv_bit_pos - 72;
                int byte_idx = sbit / 8;
                int bit_in_b = sbit % 8;
                if (bit_in_b == 0) cur_slow[byte_idx] = 0;
                if (bit) cur_slow[byte_idx] |= static_cast<uint8_t>(1u << bit_in_b);
            }
            dv_bit_pos++;
            if (dv_bit_pos >= 96) {
                dv_bit_pos = 0;
                voice_frames++;
                on_voice(voice72);
                if (dv_frame_idx == 0) {
                    int err = popcount32((sync24_sr ^ DSTAR_DATA_SYNC_24) & 0xFFFFFFu);
                    if (err <= 3) {
                        sync_misses = 0;
                        have_first_slow = false;
                    } else if (++sync_misses >= 3) {
                        dv_locked = false;
                        have_first_slow = false;
                    }
                } else {
                    uint8_t d0 = cur_slow[0] ^ DSTAR_SCRAMBLE[0];
                    uint8_t d1 = cur_slow[1] ^ DSTAR_SCRAMBLE[1];
                    uint8_t d2 = cur_slow[2] ^ DSTAR_SCRAMBLE[2];
                    if (!have_first_slow) {
                        mini[0] = d0; mini[1] = d1; mini[2] = d2;
                        have_first_slow = true;
                    } else {
                        mini[3] = d0; mini[4] = d1; mini[5] = d2;
                        have_first_slow = false;
                        handle_mini_frame(rssi, std::forward<HdrFn>(on_hdr), std::forward<SlowFn>(on_slow));
                    }
                }
                dv_frame_idx = (dv_frame_idx + 1) % 21;
            }
            return;
        }

        if (bits_seen >= 24) {
            uint16_t tail15 = static_cast<uint16_t>(sync_sr & 0x7FFFu);
            int err15 = popcount32(static_cast<uint32_t>(tail15 ^ DSTAR_FRAME_SYNC));
            if (err15 == 0 || (err15 == 1 && count_alt_bits_before_sync15() >= 6)) {
                collecting_hdr = true;
                hdr_pos = 0;
                return;
            }
            int err24 = popcount32((sync24_sr ^ DSTAR_DATA_SYNC_24) & 0xFFFFFFu);
            if (err24 <= 1) {
                dv_locked = true;
                dv_bit_pos = 0;
                dv_frame_idx = 1;
                sync_misses = 0;
                have_first_slow = false;
                msg_mask = 0;
                rep_pos = 0;
            }
        }
    }
};

// YSF (C4FM) receiver branch
struct YsfBranch {
    float polarity = 1.0f;
    uint64_t sync_sr = 0;
    int dibits_seen = 0;
    bool collecting = false;
    std::array<float, 920> frame_soft{};
    std::array<uint8_t, 920> frame_hard{};
    int frame_bit_pos = 0;
    bool locked = false;

    YsfFrameInfo state{};
    uint64_t fich_ok = 0;
    uint64_t voice_frames = 0;

    void reset() {
        sync_sr = 0;
        dibits_seen = 0;
        collecting = false;
        frame_bit_pos = 0;
        locked = false;
        fich_ok = 0;
        voice_frames = 0;
        std::memset(&state, 0, sizeof(state));
    }

    static bool decode_fich(const float soft200[200], YsfFrameInfo &info) {
        // De-interleave 20 x 10 (transmitted column-major: rx[c*20 + r] = coded[r*10 + c])
        std::array<float, 200> coded{};
        for (int r = 0; r < 20; ++r) {
            for (int c = 0; c < 10; ++c) {
                coded[static_cast<size_t>(r * 10 + c)] = soft200[static_cast<size_t>(c * 20 + r)];
            }
        }
        uint8_t golay_bytes[12]{};
        viterbi_decode_ysf(coded.data(), 100, golay_bytes, 12);

        // 4 x Golay(24,12) -> 48 bits = 6 bytes (4 data + 2 CRC-16)
        uint8_t fich[6]{};
        for (int g = 0; g < 4; ++g) {
            uint32_t cw = (static_cast<uint32_t>(golay_bytes[g * 3]) << 16)
                        | (static_cast<uint32_t>(golay_bytes[g * 3 + 1]) << 8)
                        | (static_cast<uint32_t>(golay_bytes[g * 3 + 2]));
            uint16_t d12 = 0;
            if (!golay24_decode(cw, d12)) return false;
            int bit_off = g * 12;
            for (int b = 0; b < 12; ++b) {
                if (d12 & (1u << (11 - b))) {
                    int pos = bit_off + b;
                    fich[pos / 8] |= static_cast<uint8_t>(0x80u >> (pos % 8));
                }
            }
        }
        if (!ysf_check_crc(fich, 4)) return false;

        info.fi    = static_cast<uint8_t>((fich[0] >> 6) & 0x03u);
        info.cm    = static_cast<uint8_t>((fich[0] >> 2) & 0x03u);
        info.fn    = static_cast<uint8_t>((fich[1] >> 3) & 0x07u);
        info.ft    = static_cast<uint8_t>(fich[1] & 0x07u);
        info.dt    = static_cast<uint8_t>(fich[2] & 0x03u);
        info.dg_id = static_cast<uint8_t>(fich[3] & 0x7Fu);
        return true;
    }

    static bool try_parse_ysf_gps(const uint8_t d[10], double &lat, double &lon) {
        // Basic YSF GPS format check (compact BCD degrees/minutes used in FN=5/6/7)
        // Only accept if bytes look plausibly numeric and yield valid world coordinates.
        if (d[0] == 0x20 || d[0] == 0x00 || d[0] == 0xFF) return false;
        auto bcd_valid = [](uint8_t b) { return ((b >> 4) <= 9) && ((b & 0x0F) <= 9); };
        if (!(bcd_valid(d[0]) && bcd_valid(d[1]) && bcd_valid(d[2]) && bcd_valid(d[3]))) return false;
        int deg_lat = (d[0] >> 4) * 10 + (d[0] & 0x0F);
        int min_lat = (d[1] >> 4) * 10 + (d[1] & 0x0F);
        int frac_lat = (d[2] >> 4) * 10 + (d[2] & 0x0F);
        if (deg_lat > 89 || min_lat > 59 || (d[3] != 0x50 && d[3] != 0x30)) return false;
        double la = deg_lat + (min_lat + frac_lat / 100.0) / 60.0;
        if (d[3] == 0x30) la = -la;
        if (!(bcd_valid(d[4]) && bcd_valid(d[5]) && bcd_valid(d[6]))) return false;
        int deg_lon = (d[4] >> 4) * 100 + (d[4] & 0x0F) * 10 + (d[5] >> 4);
        int min_lon = (d[5] & 0x0F) * 10 + (d[6] >> 4);
        int frac_lon = (d[6] & 0x0F) * 10;
        if (deg_lon > 179 || min_lon > 59) return false;
        double lo = deg_lon + (min_lon + frac_lon / 100.0) / 60.0;
        if (d[7] == 0x30) lo = -lo;
        lat = la;
        lon = lo;
        return true;
    }

    template <typename YsfFn, typename VoiceFn>
    void finish_frame(float rssi, YsfFn &&on_ysf, VoiceFn &&on_voice) {
        YsfFrameInfo fich_info = state;
        fich_info.rssi_dbfs = rssi;
        if (!decode_fich(frame_soft.data(), fich_info)) {
            locked = false;
            return;
        }
        locked = true;
        fich_ok++;
        state = fich_info;

        const float *pl_soft = frame_soft.data() + 200;
        const uint8_t *pl_hard = frame_hard.data() + 200;

        if (state.fi == 0 || state.fi == 2) {
            // Header / Terminator: two 360-bit DCH blocks (CSD1 / CSD2)
            for (int half = 0; half < 2; ++half) {
                const float *blk = pl_soft + half * 360;
                // De-interleave 20 x 18
                std::array<float, 360> coded{};
                for (int r = 0; r < 20; ++r) {
                    for (int c = 0; c < 18; ++c) {
                        coded[static_cast<size_t>(r * 18 + c)] = blk[static_cast<size_t>(c * 20 + r)];
                    }
                }
                uint8_t raw[22]{};
                viterbi_decode_ysf(coded.data(), 180, raw, 22);
                if (ysf_check_crc(raw, 20)) {
                    for (int i = 0; i < 20; ++i) raw[i] ^= YSF_WHITENING[i];
                    if (half == 0) {
                        copy_trimmed_ascii(state.dest, sizeof(state.dest), raw, 10);
                        copy_trimmed_ascii(state.src, sizeof(state.src), raw + 10, 10);
                    } else {
                        copy_trimmed_ascii(state.downlink, sizeof(state.downlink), raw, 10);
                        copy_trimmed_ascii(state.uplink, sizeof(state.uplink), raw + 10, 10);
                    }
                }
            }
            on_ysf(state);
            return;
        }

        if (state.fi == 1 && state.dt == 2) {
            // V/D Mode 2 (DN): 5 x (40-bit DCH + 104-bit VCH)
            std::array<float, 200> dch_il{};
            for (int s = 0; s < 5; ++s) {
                const float *sub = pl_soft + s * 144;
                std::copy(sub, sub + 40, dch_il.begin() + s * 40);

                // Extract 104-bit VCH
                const uint8_t *vch_il = pl_hard + s * 144 + 40;
                uint8_t vch[104]{};
                for (int r = 0; r < 26; ++r) {
                    for (int c = 0; c < 4; ++c) {
                        vch[r * 4 + c] = vch_il[c * 26 + r];
                    }
                }
                // De-whiten with YSF PN9
                for (int i = 0; i < 104; ++i) {
                    uint8_t w = (YSF_WHITENING[i / 8] >> (7 - (i % 8))) & 1u;
                    vch[i] ^= w;
                }
                // Majority triple-vote first 27 bits + 22 unprotected bits -> 49 bits ambe_d
                char ambe_d[49]{};
                for (int i = 0; i < 27; ++i) {
                    int sum = vch[i * 3] + vch[i * 3 + 1] + vch[i * 3 + 2];
                    ambe_d[i] = (sum >= 2) ? 1 : 0;
                }
                for (int i = 0; i < 22; ++i) {
                    ambe_d[27 + i] = vch[81 + i] ? 1 : 0;
                }
                voice_frames++;
                on_voice(ambe_d);
            }

            // Decode concatenated 200-bit DCH (20 x 10 -> K=5 Viterbi -> 12 bytes = 10 data + 2 CRC)
            std::array<float, 200> dch_coded{};
            for (int r = 0; r < 20; ++r) {
                for (int c = 0; c < 10; ++c) {
                    dch_coded[static_cast<size_t>(r * 10 + c)] = dch_il[static_cast<size_t>(c * 20 + r)];
                }
            }
            uint8_t dch[12]{};
            viterbi_decode_ysf(dch_coded.data(), 100, dch, 12);
            if (ysf_check_crc(dch, 10)) {
                for (int i = 0; i < 10; ++i) dch[i] ^= YSF_WHITENING[i];
                switch (state.fn) {
                case 0: copy_trimmed_ascii(state.dest, sizeof(state.dest), dch, 10); break;
                case 1: copy_trimmed_ascii(state.src, sizeof(state.src), dch, 10); break;
                case 2: copy_trimmed_ascii(state.downlink, sizeof(state.downlink), dch, 10); break;
                case 3: copy_trimmed_ascii(state.uplink, sizeof(state.uplink), dch, 10); break;
                case 4: copy_trimmed_ascii(state.radio_id, sizeof(state.radio_id), dch, 5); break;
                default: {
                    double lat = 0.0, lon = 0.0;
                    if (try_parse_ysf_gps(dch, lat, lon)) {
                        state.has_gps = true;
                        state.lat_deg = lat;
                        state.lon_deg = lon;
                    }
                    break;
                }
                }
            }
            on_ysf(state);
            return;
        }

        // Other modes (V/D1, Data, VW): still report valid FICH metadata
        on_ysf(state);
    }

    template <typename YsfFn, typename VoiceFn>
    void push_symbol(float raw_val, float rssi, YsfFn &&on_ysf, VoiceFn &&on_voice) {
        // raw_val is normalized by unit_dev so ideal symbols are -3, -1, +1, +3
        float val = raw_val * polarity;
        uint8_t dibit;
        if (val >= 2.0f)      dibit = 1; // +3 -> 01
        else if (val >= 0.0f) dibit = 0; // +1 -> 00
        else if (val >= -2.0f) dibit = 2; // -1 -> 10
        else                  dibit = 3; // -3 -> 11

        float soft_msb = std::clamp(-val * 0.5f, -1.0f, 1.0f);
        float soft_lsb = std::clamp((std::fabs(val) - 2.0f) / 1.5f, -1.0f, 1.0f);

        sync_sr = ((sync_sr << 2) | dibit) & YSF_SYNC_MASK_40;
        dibits_seen++;

        if (collecting) {
            frame_soft[static_cast<size_t>(frame_bit_pos)] = soft_msb;
            frame_hard[static_cast<size_t>(frame_bit_pos)] = (dibit >> 1) & 1u;
            frame_bit_pos++;
            frame_soft[static_cast<size_t>(frame_bit_pos)] = soft_lsb;
            frame_hard[static_cast<size_t>(frame_bit_pos)] = dibit & 1u;
            frame_bit_pos++;
            if (frame_bit_pos >= 920) {
                collecting = false;
                frame_bit_pos = 0;
                finish_frame(rssi, std::forward<YsfFn>(on_ysf), std::forward<VoiceFn>(on_voice));
            }
            return;
        }

        if (dibits_seen >= 20) {
            int err = popcount64((sync_sr ^ YSF_FRAME_SYNC_40) & YSF_SYNC_MASK_40);
            if (err <= 3) {
                collecting = true;
                frame_bit_pos = 0;
            }
        }
    }
};

} // namespace

struct DvC4fmDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    double if_hz = 250000.0;
    DvC4fmMode mode = DV_C4FM_MODE_AUTO;

    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf;
    FirFilter<Complex> ch_lpf;
    FirFilter<float> dv_lpf;
    FirFilter<float> ysf_lpf;
    int decim = 0;

    Complex prev_iq{1.0f, 0.0f};
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / SYMBOL_FS;
    float prev_fm = 0.0f, cur_fm = 0.0f;

    // D-STAR clock recovery
    float dv_dc = 0.0f;
    float dv_env = 0.3f;
    float dv_prev_s = 0.0f;
    double dv_bit_phase = 0.0;
    DstarBranch dv_pos, dv_neg;

    // YSF (C4FM) clock & deviation recovery
    float ysf_dc = 0.0f;
    float ysf_peak_ema = 0.048f; // ~1944 Hz @ 256 kHz FM discriminator
    float ysf_unit_dev = 0.016f;
    float ysf_prev_s = 0.0f;
    double ysf_sym_phase = 0.0;
    YsfBranch ysf_pos, ysf_neg;

    // AUTO detection state (atomic for lock-free audio gating)
    std::atomic<int> detected_mode{0};
    int hold_samples = 0;

    // Optional external libmbe session + 8 kHz -> 48 kHz upsampler
    sdrmaster::MbeSynthSession mbe_dv;
    sdrmaster::MbeSynthSession mbe_ysf;
    float up_prev = 0.0f;
    std::array<float, 960 * 2> stereo_out{};

    float pwr_ema = 1e-6f;
    float rssi_dbfs = -90.0f;

    DvC4fmAudioCallback audio_cb = nullptr;
    DprsHeaderCallback dv_hdr_cb = nullptr;
    DprsSlowDataCallback dv_slow_cb = nullptr;
    YsfFrameCallback ysf_cb = nullptr;
    void *ud = nullptr;

    DvC4fmDemodContext() {
        dv_pos.polarity = 1.0f;
        dv_neg.polarity = -1.0f;
        ysf_pos.polarity = 1.0f;
        ysf_neg.polarity = -1.0f;
        configure(2048000.0, 250000.0, DV_C4FM_MODE_AUTO);
    }

    void configure(double fs, double offset_hz, DvC4fmMode m) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        if_hz = offset_hz;
        mode = m;
        stage1_lpf.design_lowpass(63, 20000.0, in_fs);
        double ch_cut = (m == DV_C4FM_MODE_DV) ? 4500.0 : 6500.0;
        ch_lpf.design_lowpass(47, ch_cut, INTERM_FS);
        dv_lpf.design_lowpass(25, 3200.0, SYMBOL_FS);
        ysf_lpf.design_lowpass(25, 4800.0, SYMBOL_FS);
        resample_step = INTERM_FS / SYMBOL_FS;
        reset();
    }

    void reset() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        ch_lpf.reset();
        dv_lpf.reset();
        ysf_lpf.reset();
        decim = 0;
        prev_iq = Complex(1.0f, 0.0f);
        resample_pos = 0.0;
        prev_fm = cur_fm = 0.0f;

        dv_dc = 0.0f;
        dv_env = 0.25f;
        dv_prev_s = 0.0f;
        dv_bit_phase = 0.0;
        dv_pos.reset();
        dv_neg.reset();

        ysf_dc = 0.0f;
        ysf_peak_ema = 0.048f;
        ysf_unit_dev = 0.016f;
        ysf_prev_s = 0.0f;
        ysf_sym_phase = 0.0;
        ysf_pos.reset();
        ysf_neg.reset();

        detected_mode.store(0, std::memory_order_relaxed);
        hold_samples = 0;
        up_prev = 0.0f;
        mbe_dv.reset();
        mbe_ysf.reset();
    }

    void emit_8k_upsampled(const float pcm160[160]) {
        if (!audio_cb) return;
        int out_idx = 0;
        for (int i = 0; i < 160; ++i) {
            float cur = pcm160[i];
            for (int k = 1; k <= 6; ++k) {
                float t = static_cast<float>(k) / 6.0f;
                float s = up_prev + (cur - up_prev) * t;
                stereo_out[static_cast<size_t>(out_idx * 2)] = s;
                stereo_out[static_cast<size_t>(out_idx * 2 + 1)] = s;
                out_idx++;
            }
            up_prev = cur;
        }
        audio_cb(stereo_out.data(), 960, ud);
    }

    void mark_digital(int kind) {
        detected_mode.store(kind, std::memory_order_relaxed);
        hold_samples = DIGITAL_HOLD_SAMPLES;
    }

    void feed_48k_fm(float raw_fm) {
        if (hold_samples > 0) {
            hold_samples--;
            if (hold_samples == 0 && !dv_pos.dv_locked && !dv_neg.dv_locked && !ysf_pos.locked && !ysf_neg.locked) {
                detected_mode.store(0, std::memory_order_relaxed);
            }
        }

        // 1. D-STAR DV branch
        if (mode == DV_C4FM_MODE_AUTO || mode == DV_C4FM_MODE_DV) {
            float x = dv_lpf.process(raw_fm);
            dv_dc = 0.999f * dv_dc + 0.001f * x;
            float s = x - dv_dc;
            dv_env = 0.995f * dv_env + 0.005f * std::max(std::abs(s), 0.02f);

            if ((s > 0.0f) != (dv_prev_s > 0.0f)) {
                double err = dv_bit_phase - 0.5;
                if (err > 0.5) err -= 1.0;
                if (err < -0.5) err += 1.0;
                dv_bit_phase -= err * 0.25;
            }
            dv_prev_s = s;
            dv_bit_phase += 0.1; // 4800 / 48000
            if (dv_bit_phase >= 1.0) {
                dv_bit_phase -= 1.0;
                float soft = std::clamp(s / std::max(dv_env, 0.02f), -1.0f, 1.0f);
                auto on_hdr = [this](const DprsHeaderInfo &hdr) {
                    mark_digital(1);
                    if (dv_hdr_cb) dv_hdr_cb(&hdr, ud);
                };
                auto on_slow = [this](int kind, const uint8_t *data, int len) {
                    mark_digital(1);
                    if (dv_slow_cb) dv_slow_cb(kind, data, len, ud);
                };
                auto on_voice = [this](const uint8_t bits72[72]) {
                    mark_digital(1);
                    float pcm160[160]{};
                    if (mbe_dv.decode_dstar_72(bits72, pcm160)) {
                        emit_8k_upsampled(pcm160);
                    }
                };
                dv_pos.push_soft_bit(soft, rssi_dbfs, on_hdr, on_slow, on_voice);
                if (!dv_pos.dv_locked) {
                    dv_neg.push_soft_bit(soft, rssi_dbfs, on_hdr, on_slow, on_voice);
                }
            }
        }

        // 2. C4FM (YSF) branch
        if (mode == DV_C4FM_MODE_AUTO || mode == DV_C4FM_MODE_C4FM) {
            float y = ysf_lpf.process(raw_fm);
            ysf_dc = 0.9992f * ysf_dc + 0.0008f * y;
            float s = y - ysf_dc;

            // Track outer +/-3 symbol peak envelope (fast attack, slow decay)
            float abs_s = std::fabs(s);
            if (abs_s > ysf_peak_ema) {
                ysf_peak_ema = 0.90f * ysf_peak_ema + 0.10f * std::min(abs_s, 0.5f);
            } else {
                ysf_peak_ema = 0.9997f * ysf_peak_ema + 0.0003f * std::max(abs_s, 0.012f);
            }
            ysf_unit_dev = std::clamp(ysf_peak_ema / 3.0f, 0.004f, 0.2f);

            if ((s > 0.0f) != (ysf_prev_s > 0.0f)) {
                double err = ysf_sym_phase - 0.5;
                if (err > 0.5) err -= 1.0;
                if (err < -0.5) err += 1.0;
                ysf_sym_phase -= err * 0.22;
            }
            ysf_prev_s = s;
            ysf_sym_phase += 0.1; // 4800 / 48000
            if (ysf_sym_phase >= 1.0) {
                ysf_sym_phase -= 1.0;
                float norm = s / std::max(ysf_unit_dev, 0.005f);
                auto on_ysf = [this](const YsfFrameInfo &info) {
                    mark_digital(2);
                    if (ysf_cb) ysf_cb(&info, ud);
                };
                auto on_voice = [this](const char ambe_d[49]) {
                    mark_digital(2);
                    float pcm160[160]{};
                    if (mbe_ysf.decode_ambe2450_49(ambe_d, pcm160)) {
                        emit_8k_upsampled(pcm160);
                    }
                };
                ysf_pos.push_symbol(norm, rssi_dbfs, on_ysf, on_voice);
                if (!ysf_pos.locked) {
                    ysf_neg.push_symbol(norm, rssi_dbfs, on_ysf, on_voice);
                }
            }
        }
    }
};

extern "C" DvC4fmDemodContext *dv_c4fm_demod_create(void) {
    return new DvC4fmDemodContext();
}

extern "C" void dv_c4fm_demod_destroy(DvC4fmDemodContext *ctx) {
    delete ctx;
}

extern "C" void dv_c4fm_demod_reset(DvC4fmDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset();
}

extern "C" void dv_c4fm_demod_configure(
    DvC4fmDemodContext *ctx,
    double sample_rate_hz,
    double if_freq_hz,
    DvC4fmMode mode
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, if_freq_hz, mode);
}

extern "C" void dv_c4fm_demod_set_callbacks(
    DvC4fmDemodContext *ctx,
    DvC4fmAudioCallback audio_cb,
    DprsHeaderCallback dv_hdr_cb,
    DprsSlowDataCallback dv_slow_cb,
    YsfFrameCallback ysf_cb,
    void *userdata
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->audio_cb = audio_cb;
    ctx->dv_hdr_cb = dv_hdr_cb;
    ctx->dv_slow_cb = dv_slow_cb;
    ctx->ysf_cb = ysf_cb;
    ctx->ud = userdata;
}

extern "C" void dv_c4fm_demod_feed_iq_u8(DvC4fmDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);

    const size_t n = byte_len / 2;
    const double dphase = -TWO_PI * ctx->if_hz / ctx->in_fs;

    for (size_t i = 0; i < n; ++i) {
        float re = (static_cast<float>(iq[i * 2]) - 127.5f) * (1.0f / 128.0f);
        float im = (static_cast<float>(iq[i * 2 + 1]) - 127.5f) * (1.0f / 128.0f);
        float c = static_cast<float>(std::cos(ctx->nco_phase));
        float s = static_cast<float>(std::sin(ctx->nco_phase));
        ctx->nco_phase += dphase;
        if (ctx->nco_phase > TWO_PI) ctx->nco_phase -= TWO_PI;
        else if (ctx->nco_phase < -TWO_PI) ctx->nco_phase += TWO_PI;

        Complex mixed(re * c - im * s, re * s + im * c);
        Complex f1 = ctx->stage1_lpf.process(mixed);
        if (++ctx->decim >= 8) {
            ctx->decim = 0;
            Complex ch = ctx->ch_lpf.process(f1);
            float p = std::norm(ch);
            ctx->pwr_ema = 0.998f * ctx->pwr_ema + 0.002f * p;
            ctx->rssi_dbfs = 10.0f * std::log10(std::max(ctx->pwr_ema, 1e-10f));

            Complex prod = ch * std::conj(ctx->prev_iq);
            ctx->prev_iq = ch;
            float fm = std::atan2(prod.imag(), prod.real());

            ctx->prev_fm = ctx->cur_fm;
            ctx->cur_fm = fm;
            while (ctx->resample_pos < 1.0) {
                float interp = ctx->prev_fm + static_cast<float>(ctx->resample_pos) * (ctx->cur_fm - ctx->prev_fm);
                ctx->feed_48k_fm(interp);
                ctx->resample_pos += ctx->resample_step;
            }
            ctx->resample_pos -= 1.0;
        }
    }
}

extern "C" void dv_c4fm_demod_get_status(DvC4fmDemodContext *ctx, DvC4fmStatus *out) {
    if (!ctx || !out) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    std::memset(out, 0, sizeof(*out));
    out->detected_mode = ctx->detected_mode.load(std::memory_order_relaxed);
    out->dv_locked = ctx->dv_pos.dv_locked || ctx->dv_neg.dv_locked;
    out->ysf_locked = ctx->ysf_pos.locked || ctx->ysf_neg.locked;
    out->mbe_available = mbe_loader_is_available();
    out->dv_headers_ok = ctx->dv_pos.headers_ok + ctx->dv_neg.headers_ok;
    out->dv_voice_frames = ctx->dv_pos.voice_frames + ctx->dv_neg.voice_frames;
    out->ysf_fich_ok = ctx->ysf_pos.fich_ok + ctx->ysf_neg.fich_ok;
    out->ysf_voice_frames = ctx->ysf_pos.voice_frames + ctx->ysf_neg.voice_frames;
    const YsfBranch &yb = (ctx->ysf_pos.fich_ok >= ctx->ysf_neg.fich_ok) ? ctx->ysf_pos : ctx->ysf_neg;
    out->ysf_fi = yb.state.fi;
    out->ysf_dt = yb.state.dt;
    out->ysf_dg_id = yb.state.dg_id;
    std::memcpy(out->ysf_src, yb.state.src, sizeof(out->ysf_src));
    std::memcpy(out->ysf_dest, yb.state.dest, sizeof(out->ysf_dest));
    std::memcpy(out->ysf_downlink, yb.state.downlink, sizeof(out->ysf_downlink));
    std::memcpy(out->ysf_uplink, yb.state.uplink, sizeof(out->ysf_uplink));
    std::memcpy(out->ysf_radio_id, yb.state.radio_id, sizeof(out->ysf_radio_id));
    out->ysf_has_gps = yb.state.has_gps;
    out->ysf_lat_deg = yb.state.lat_deg;
    out->ysf_lon_deg = yb.state.lon_deg;
    out->signal_dbfs = ctx->rssi_dbfs;
}

extern "C" bool dv_c4fm_demod_is_digital_active(DvC4fmDemodContext *ctx) {
    if (!ctx) return false;
    return ctx->detected_mode.load(std::memory_order_relaxed) != 0;
}
