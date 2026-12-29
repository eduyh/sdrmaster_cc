#include "dsp_internal.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace isdbt {

// ===================== Reed-Solomon RS(204, 188) =====================
// GF(2^8), primitive polynomial x^8 + x^4 + x^3 + x^2 + 1 (0x11D), fcr=0, alpha=2

ReedSolomon204_188::ReedSolomon204_188() {
    uint16_t x = 1;
    for (int i = 0; i < 255; ++i) {
        exp_[i] = static_cast<uint8_t>(x);
        exp_[i + 255] = static_cast<uint8_t>(x);
        log_[x] = static_cast<uint8_t>(i);
        x <<= 1;
        if (x & 0x100) x ^= 0x11D;
    }
    log_[0] = 0;
    exp_[510] = exp_[0];
    exp_[511] = exp_[1];

    // Generator polynomial: prod_{i=0}^{15} (x - alpha^i)
    std::array<uint8_t, 17> g{};
    g[0] = 1; // coefficient of x^0 initially
    for (int i = 0; i < 16; ++i) {
        uint8_t r = exp_[i];
        std::array<uint8_t, 17> next{};
        for (int j = 0; j <= i; ++j) {
            next[j + 1] ^= g[j];
            next[j] ^= gf_mul(g[j], r);
        }
        g = next;
    }
    // Store highest power first: gen_[0] = coeff of x^16 (=1), gen_[16] = coeff of x^0
    for (int j = 0; j <= 16; ++j) {
        gen_[j] = g[16 - j];
    }
}

uint8_t ReedSolomon204_188::gf_mul(uint8_t a, uint8_t b) const {
    if (a == 0 || b == 0) return 0;
    return exp_[log_[a] + log_[b]];
}

uint8_t ReedSolomon204_188::gf_inv(uint8_t a) const {
    if (a == 0) return 0;
    return exp_[255 - log_[a]];
}

uint8_t ReedSolomon204_188::gf_div(uint8_t a, uint8_t b) const {
    if (a == 0) return 0;
    return exp_[log_[a] + 255 - log_[b]];
}

void ReedSolomon204_188::encode(const uint8_t msg[188], uint8_t out[204]) const {
    std::memcpy(out, msg, 188);
    uint8_t rem[16] = {};
    for (int i = 0; i < 188; ++i) {
        uint8_t fb = msg[i] ^ rem[0];
        for (int j = 0; j < 15; ++j) {
            rem[j] = rem[j + 1] ^ gf_mul(fb, gen_[j + 1]);
        }
        rem[15] = gf_mul(fb, gen_[16]);
    }
    std::memcpy(out + 188, rem, 16);
}

bool ReedSolomon204_188::check_syndromes(const uint8_t cw[204]) const {
    for (int i = 0; i < 16; ++i) {
        uint8_t s = 0;
        uint8_t root = exp_[i];
        for (int j = 0; j < 204; ++j) {
            s = gf_mul(s, root) ^ cw[j];
        }
        if (s != 0) return false;
    }
    return true;
}

int ReedSolomon204_188::decode(uint8_t cw[204]) const {
    uint8_t s[16];
    bool any_err = false;
    for (int i = 0; i < 16; ++i) {
        uint8_t sum = 0;
        uint8_t root = exp_[i];
        for (int j = 0; j < 204; ++j) {
            sum = gf_mul(sum, root) ^ cw[j];
        }
        s[i] = sum;
        if (sum != 0) any_err = true;
    }
    if (!any_err) return 0;

    // Berlekamp-Massey algorithm to find error locator polynomial lambda(x)
    uint8_t lambda[17] = {1};
    uint8_t old_lambda[17] = {1};
    int L = 0;
    int m = 1;
    uint8_t b = 1;

    for (int n = 0; n < 16; ++n) {
        uint8_t d = s[n];
        for (int i = 1; i <= L; ++i) {
            d ^= gf_mul(lambda[i], s[n - i]);
        }
        if (d == 0) {
            m++;
        } else {
            uint8_t temp[17];
            std::memcpy(temp, lambda, sizeof(lambda));
            uint8_t coef = gf_div(d, b);
            for (int i = m; i < 17; ++i) {
                lambda[i] ^= gf_mul(coef, old_lambda[i - m]);
            }
            if (2 * L <= n) {
                L = n + 1 - L;
                std::memcpy(old_lambda, temp, sizeof(old_lambda));
                b = d;
                m = 1;
            } else {
                m++;
            }
        }
    }

    if (L == 0 || L > 8) return -1;

    // Chien search for roots of lambda(x) at X_k^-1 = alpha^(-pos_from_end)
    int err_pos[8];
    uint8_t err_inv_loc[8];
    int found = 0;
    for (int pos = 0; pos < 204; ++pos) {
        int power = 203 - pos; // degree of byte pos
        // Evaluate lambda(alpha^-power)
        uint8_t x_inv = exp_[(255 - (power % 255)) % 255];
        uint8_t eval = lambda[0];
        uint8_t x_pow = x_inv;
        for (int i = 1; i <= L; ++i) {
            eval ^= gf_mul(lambda[i], x_pow);
            x_pow = gf_mul(x_pow, x_inv);
        }
        if (eval == 0) {
            if (found >= L) return -1;
            err_pos[found] = pos;
            err_inv_loc[found] = x_inv;
            found++;
        }
    }
    if (found != L) return -1;

    // Error evaluator polynomial omega(x) = s(x) * lambda(x) mod x^16
    uint8_t omega[16] = {};
    for (int i = 0; i < 16; ++i) {
        uint8_t acc = 0;
        for (int j = 0; j <= std::min(i, L); ++j) {
            acc ^= gf_mul(s[i - j], lambda[j]);
        }
        omega[i] = acc;
    }

    // Forney algorithm (fcr = 0 => e_k = X_k * omega(X_k^-1) / lambda'(X_k^-1))
    uint8_t corrected[204];
    std::memcpy(corrected, cw, 204);
    for (int k = 0; k < L; ++k) {
        uint8_t xi = err_inv_loc[k];
        uint8_t x_loc = gf_inv(xi);

        // omega(xi)
        uint8_t num = 0;
        uint8_t xp = 1;
        for (int i = 0; i < 16; ++i) {
            num ^= gf_mul(omega[i], xp);
            xp = gf_mul(xp, xi);
        }
        // lambda'(xi) = sum_{i odd} lambda[i] * xi^(i-1)
        uint8_t den = 0;
        uint8_t xi2 = gf_mul(xi, xi);
        uint8_t xp2 = 1;
        for (int i = 1; i <= L; i += 2) {
            den ^= gf_mul(lambda[i], xp2);
            xp2 = gf_mul(xp2, xi2);
        }
        if (den == 0) return -1;
        uint8_t mag = gf_mul(x_loc, gf_div(num, den));
        corrected[err_pos[k]] ^= mag;
    }

    if (!check_syndromes(corrected)) return -1;
    std::memcpy(cw, corrected, 204);
    return L;
}

// ===================== Soft-Decision Viterbi K=7 =====================
// ARIB STD-B31: G1 = 171_8 (1+D+D^2+D^3+D^6), G2 = 133_8 (1+D^2+D^3+D^5+D^6)
// Shift register: reg = (prev_state >> 1) | (new_bit << 6)
//   bit 6 = D^0 (new_bit), bit 5 = D^1, ..., bit 0 = D^6
//   next_state = reg >> 1 (wait: state holds 6 previous bits [D^1..D^6], so next_state = reg >> 1 = (prev_state >> 1) | (new_bit << 5))

static inline uint8_t parity7(uint8_t x) {
    x ^= x >> 4;
    x ^= x >> 2;
    x ^= x >> 1;
    return x & 1;
}

ViterbiK7::ViterbiK7() {
    for (int s = 0; s < NUM_STATES; ++s) {
        for (int b = 0; b < 2; ++b) {
            uint8_t reg = static_cast<uint8_t>((s >> 1) | (b << 6));
            // Wait: if state s holds [D^1, D^2, D^3, D^4, D^5, D^6] in bits [5..0]:
            // Then for current input b at D^0:
            //   7-bit reg = [D^0, D^1, D^2, D^3, D^4, D^5, D^6] = (b << 6) | s!
            //   Next state (for next bit) = [D^0, D^1, D^2, D^3, D^4, D^5] = reg >> 1 = (b << 5) | (s >> 1)!
            reg = static_cast<uint8_t>((b << 6) | s);
            uint8_t ns = static_cast<uint8_t>(reg >> 1);
            uint8_t x = parity7(reg & 0171);
            uint8_t y = parity7(reg & 0133);
            trans_next_[s][b] = ns;
            trans_x_[s][b] = x ? -1.0f : 1.0f;
            trans_y_[s][b] = y ? -1.0f : 1.0f;
        }
    }
    reset();
}

void ViterbiK7::reset() {
    for (int s = 0; s < NUM_STATES; ++s) {
        metric_[s] = (s == 0) ? 0.0f : -1e9f;
    }
    for (auto &row : prev_state_) row.fill(0);
    for (auto &row : prev_bit_) row.fill(0);
    hist_pos_ = 0;
    steps_ = 0;
}

bool ViterbiK7::step(float llr_x, float llr_y, uint8_t &out_bit) {
    // Clamp LLRs to prevent numerical blow-up
    llr_x = std::clamp(llr_x, -16.0f, 16.0f);
    llr_y = std::clamp(llr_y, -16.0f, 16.0f);

    for (int ns = 0; ns < NUM_STATES; ++ns) {
        next_metric_[ns] = -1e18f;
    }

    for (int s = 0; s < NUM_STATES; ++s) {
        float ms = metric_[s];
        if (ms < -1e8f) continue;
        for (int b = 0; b < 2; ++b) {
            uint8_t ns = trans_next_[s][b];
            float cand = ms + llr_x * trans_x_[s][b] + llr_y * trans_y_[s][b];
            if (cand > next_metric_[ns]) {
                next_metric_[ns] = cand;
                prev_state_[hist_pos_][ns] = static_cast<uint8_t>(s);
                prev_bit_[hist_pos_][ns] = static_cast<uint8_t>(b);
            }
        }
    }

    // Normalize metrics by max to prevent drift
    float max_m = -1e18f;
    int best_s = 0;
    for (int ns = 0; ns < NUM_STATES; ++ns) {
        if (next_metric_[ns] > max_m) {
            max_m = next_metric_[ns];
            best_s = ns;
        }
    }
    for (int ns = 0; ns < NUM_STATES; ++ns) {
        metric_[ns] = next_metric_[ns] - max_m;
    }

    hist_pos_ = (hist_pos_ + 1) % TRACEBACK;
    steps_++;

    if (steps_ < TRACEBACK) {
        return false;
    }

    int pos = (hist_pos_ - 1 + TRACEBACK) % TRACEBACK;
    int s = best_s;
    uint8_t bit = 0;
    for (int i = 0; i < TRACEBACK; ++i) {
        bit = prev_bit_[pos][s];
        s = prev_state_[pos][s];
        pos = (pos - 1 + TRACEBACK) % TRACEBACK;
    }
    out_bit = bit;
    return true;
}

// ===================== FEC Chain =====================

FecChain::FecChain() {
    reset();
}

void FecChain::set_ts_callback(IsdbtTsCallback cb, void *userdata) {
    ts_cb_ = cb;
    ts_ud_ = userdata;
}

uint8_t FecChain::clock_prbs_byte(uint16_t &reg) {
    uint8_t out = 0;
    for (int i = 0; i < 8; ++i) {
        uint16_t fb = ((reg >> 13) ^ (reg >> 14)) & 1u;
        reg = static_cast<uint16_t>(((reg << 1) | fb) & 0x7FFFu);
        out = static_cast<uint8_t>((out << 1) | fb);
    }
    return out;
}

void FecChain::configure(int mod_bits, int code_rate_idx, int time_interleaving) {
    if (configured_ &&
        mod_bits_ == mod_bits &&
        code_rate_idx_ == code_rate_idx &&
        time_interleaving_ == time_interleaving) {
        return;
    }
    mod_bits_ = mod_bits;
    code_rate_idx_ = code_rate_idx;
    time_interleaving_ = time_interleaving;
    tsp_per_frame_ = tsps_per_frame(mod_bits_, code_rate_idx_);
    configured_ = true;

    // Initialize time de-interleaver circular buffers (exact delay = I * (95 - mi))
    for (int i = 0; i < DATA_CARRIERS; ++i) {
        int mi = (5 * i) % 96;
        int delay = time_interleaving_ * (95 - mi);
        tdi_sym_[i].assign(static_cast<size_t>(delay), Complex(0.0f, 0.0f));
        tdi_csi_[i].assign(static_cast<size_t>(delay), 0.0f);
        tdi_pos_[i] = 0;
    }

    // Initialize bit de-interleaver circular buffers (exact delay = bdi_delay_[b])
    const int *delays = BIT_DELAY_QPSK;
    if (mod_bits_ == 4) delays = BIT_DELAY_16QAM;
    else if (mod_bits_ == 6) delays = BIT_DELAY_64QAM;
    for (int b = 0; b < 6; ++b) {
        bdi_delay_[b] = (b < mod_bits_) ? delays[b] : 0;
        bdi_buf_[b].assign(static_cast<size_t>(bdi_delay_[b]), 0.0f);
        bdi_pos_[b] = 0;
    }

    // Precompute PRBS table for a full OFDM frame (ARIB STD-B31 init = 0x00A9)
    prbs_tables_.resize(static_cast<size_t>(tsp_per_frame_));
    uint16_t reg = 0x00A9;
    for (int p = 0; p < tsp_per_frame_; ++p) {
        for (int b = 0; b < 203; ++b) {
            prbs_tables_[p][b] = clock_prbs_byte(reg);
        }
        // Clock 8 bits for sync byte at position 203 (not XORed)
        (void)clock_prbs_byte(reg);
    }

    punc_idx_ = 0;
    punc_phase_ = 0;
    skip_coded_bits_ = 0;
    vit_pair_len_ = 0;
    viterbi_.reset();
    cur_byte_ = 0;
    cur_byte_bits_ = 0;
    bit_write_ = 0;
    bit_count_ = 0;
    decoded_byte_count_ = 0;
    raw_write_ = 0;
    raw_count_ = 0;
    byte_synced_ = false;
    prbs_locked_ = false;
    prbs_search_buf_.clear();
    ts_locked_ = false;
    sym_since_lock_attempt_ = 0;
}

void FecChain::reset() {
    configured_ = false;
    ts_locked_ = false;
    ts_packets_ = 0;
    rs_corrected_bytes_ = 0;
    rs_uncorrectable_ = 0;
    bitrate_kbps_ = 0.0f;
    sym_count_ = 0;
    byte_synced_ = false;
    prbs_locked_ = false;
    prbs_search_buf_.clear();
    raw_write_ = 0;
    raw_count_ = 0;
    bit_write_ = 0;
    bit_count_ = 0;
    cur_byte_ = 0;
    cur_byte_bits_ = 0;
    cur_blk_len_ = 0;
    skip_coded_bits_ = 0;
    viterbi_.reset();
}

void FecChain::process_symbol(const OfdmSymbol &sym, bool is_frame_start) {
    if (!configured_) return;
    sym_count_++;

    const auto &tables = AribTables::instance();
    const auto &carrier_map = tables.data_carriers[sym.sym_mod4 & 3];

    // 1. Extract 384 data carriers and frequency de-interleave
    std::array<Complex, DATA_CARRIERS> deint_sym{};
    std::array<float, DATA_CARRIERS> deint_csi{};
    for (int i = 0; i < DATA_CARRIERS; ++i) {
        int perm_src = FREQ_PERM_MODE3[i];
        int c = carrier_map[perm_src];
        deint_sym[i] = sym.eq[c];
        deint_csi[i] = sym.csi[c];
    }

    // 2. Time de-interleave (carrier i delayed by I * (95 - (5*i % 96)))
    std::array<Complex, DATA_CARRIERS> td_sym{};
    std::array<float, DATA_CARRIERS> td_csi{};
    for (int i = 0; i < DATA_CARRIERS; ++i) {
        int cap = static_cast<int>(tdi_sym_[i].size());
        if (cap == 0) {
            td_sym[i] = deint_sym[i];
            td_csi[i] = deint_csi[i];
        } else {
            int pos = tdi_pos_[i];
            td_sym[i] = tdi_sym_[i][pos];
            td_csi[i] = tdi_csi_[i][pos];
            tdi_sym_[i][pos] = deint_sym[i];
            tdi_csi_[i][pos] = deint_csi[i];
            tdi_pos_[i] = (pos + 1) % cap;
        }
    }

    // 3. Soft-decision demapping + bit de-interleaving (MSB-first into Viterbi)
    constexpr float TH_16QAM = 2.0f / 3.16227766f; // 2/sqrt(10)
    constexpr float TH_64QAM = 2.0f / 6.48074070f; // 2/sqrt(42)

    for (int i = 0; i < DATA_CARRIERS; ++i) {
        float re = td_sym[i].real();
        float im = td_sym[i].imag();
        float w = std::clamp(td_csi[i], 0.05f, 4.0f);

        float llr[6] = {};
        if (mod_bits_ == 2) {
            // QPSK: b1=Re<0, b0=Im<0
            llr[1] = re * w;
            llr[0] = im * w;
        } else if (mod_bits_ == 4) {
            // 16QAM: b3=Re<0, b2=Im<0, b1=|Re|<d, b0=|Im|<d
            llr[3] = re * w;
            llr[2] = im * w;
            llr[1] = (std::fabs(re) - TH_16QAM) * w;
            llr[0] = (std::fabs(im) - TH_16QAM) * w;
        } else {
            // 64QAM
            float are = std::fabs(re);
            float aim = std::fabs(im);
            llr[5] = re * w;
            llr[4] = im * w;
            llr[3] = (are - 2.0f * TH_64QAM) * w;
            llr[2] = (aim - 2.0f * TH_64QAM) * w;
            llr[1] = (std::fabs(are - 2.0f * TH_64QAM) - TH_64QAM) * w;
            llr[0] = (std::fabs(aim - 2.0f * TH_64QAM) - TH_64QAM) * w;
        }

        // Bit de-interleave each bit stream, output MSB-first (b = mod_bits_ - 1 .. 0)
        float out_llr[6] = {};
        for (int b = 0; b < mod_bits_; ++b) {
            int cap = static_cast<int>(bdi_buf_[b].size());
            if (cap == 0) {
                out_llr[b] = llr[b];
            } else {
                int pos = bdi_pos_[b];
                out_llr[b] = bdi_buf_[b][pos];
                bdi_buf_[b][pos] = llr[b];
                bdi_pos_[b] = (pos + 1) % cap;
            }
        }

        for (int b = mod_bits_ - 1; b >= 0; --b) {
            push_coded_bit(out_llr[b]);
        }
    }

    // If not byte-synced after time interleaver fills + ~1 frame margin, step depuncture phase by 1 coded bit
    if (!byte_synced_) {
        sym_since_lock_attempt_++;
        int wait_syms = time_interleaving_ * 96 + 260;
        PunctureInfo p = get_puncture_info(code_rate_idx_);
        if (sym_since_lock_attempt_ > wait_syms) {
            sym_since_lock_attempt_ = time_interleaving_ * 96; // subsequent phase checks only need ~260 syms
            if (p.n > 1) {
                punc_phase_ = (punc_phase_ + 1) % p.n;
                skip_coded_bits_ = 1; // drop 1 coded bit to advance puncture phase by exactly 1
                punc_idx_ = 0;
                vit_pair_len_ = 0;
                raw_count_ = 0;
                raw_write_ = 0;
                bit_count_ = 0;
                bit_write_ = 0;
                cur_byte_ = 0;
                cur_byte_bits_ = 0;
                viterbi_.reset();
            }
        }
    } else {
        sym_since_lock_attempt_ = 0;
    }

    // Compute theoretical 1seg TS bitrate for status display
    bitrate_kbps_ = static_cast<float>(tsp_per_frame_) * 188.0f * 8.0f /
                    (204.0f * 1.134f); // approx Mode 3 GI 1/8 frame duration ~0.231s -> refine:
    (void)is_frame_start;
    double frame_dur = static_cast<double>(SYM_PER_FRAME) * (1024.0 + 128.0) / ISDBT_BASE_FS;
    bitrate_kbps_ = static_cast<float>((tsp_per_frame_ * 188.0 * 8.0) / (frame_dur * 1000.0));
}

void FecChain::push_coded_bit(float llr) {
    if (skip_coded_bits_ > 0) {
        skip_coded_bits_--;
        return;
    }
    PunctureInfo p = get_puncture_info(code_rate_idx_);
    int pat_len = 2 * p.k;

    // Emit erasures (0.0) for punctured positions
    while (p.pattern[punc_idx_] == 0) {
        vit_pair_[vit_pair_len_++] = 0.0f;
        punc_idx_ = (punc_idx_ + 1) % pat_len;
        if (vit_pair_len_ == 2) {
            uint8_t bit = 0;
            if (viterbi_.step(vit_pair_[0], vit_pair_[1], bit)) {
                push_decoded_bit(bit);
            }
            vit_pair_len_ = 0;
        }
    }

    vit_pair_[vit_pair_len_++] = llr;
    punc_idx_ = (punc_idx_ + 1) % pat_len;
    if (vit_pair_len_ == 2) {
        uint8_t bit = 0;
        if (viterbi_.step(vit_pair_[0], vit_pair_[1], bit)) {
            push_decoded_bit(bit);
        }
        vit_pair_len_ = 0;
    }
}

void FecChain::push_decoded_bit(uint8_t bit) {
    if (!byte_synced_) {
        bit_buf_[bit_write_] = bit & 1u;
        bit_write_ = (bit_write_ + 1) & BIT_BUF_MASK;
        if (bit_count_ < BIT_BUF_SIZE) bit_count_++;
        cur_byte_ = static_cast<uint8_t>((cur_byte_ << 1) | (bit & 1u));
        if (cur_byte_ == 0x47) {
            try_lock_bit_sync();
        }
        return;
    }

    cur_byte_ = static_cast<uint8_t>((cur_byte_ << 1) | (bit & 1u));
    if (++cur_byte_bits_ == 8) {
        push_decoded_byte(cur_byte_);
        cur_byte_ = 0;
        cur_byte_bits_ = 0;
    }
}

void FecChain::try_lock_bit_sync() {
    // Need enough bits for 2300 bytes of Forney history (2300 * 8 = 18400 bits)
    // and at least 5 consecutive 0x47 sync bytes spaced 204 bytes (1632 bits) apart.
    constexpr uint32_t NEEDED_BITS = 2300 * 8;
    if (bit_count_ < NEEDED_BITS) return;

    auto read_byte_ending_at = [this](uint32_t lag_bits) -> uint8_t {
        uint8_t v = 0;
        uint32_t start = (bit_write_ - 1 - lag_bits - 7) & BIT_BUF_MASK;
        for (int k = 0; k < 8; ++k) {
            v = static_cast<uint8_t>((v << 1) | bit_buf_[(start + k) & BIT_BUF_MASK]);
        }
        return v;
    };

    // Check 5 consecutive 0x47 sync bytes spaced 1632 bits apart (on Forney branch 11, delay = 0)
    for (int k = 1; k < 5; ++k) {
        if (read_byte_ending_at(static_cast<uint32_t>(k * 1632)) != 0x47) {
            return;
        }
    }

    // Reconstruct the last 2300 bit-aligned bytes into raw_buf_ so Forney deinterleaving starts immediately!
    constexpr int PREFILL_BYTES = 2300;
    raw_write_ = 0;
    raw_count_ = 0;
    for (int back = PREFILL_BYTES - 1; back >= 0; --back) {
        raw_buf_[raw_write_] = read_byte_ending_at(static_cast<uint32_t>(back * 8));
        raw_write_ = (raw_write_ + 1) % RAW_BUF_SIZE;
        raw_count_++;
    }
    decoded_byte_count_ = static_cast<uint64_t>(PREFILL_BYTES);

    // The latest byte (n = PREFILL_BYTES - 1) is the 0x47 sync byte on Forney branch 11.
    // Set byte_branch_phase_ so (n + byte_branch_phase_) % 12 == 11, and next byte is branch 0!
    uint64_t last_n = decoded_byte_count_ - 1;
    byte_branch_phase_ = static_cast<int>((11 - (last_n % 12) + 12) % 12);
    byte_next_read_ = decoded_byte_count_;
    byte_synced_ = true;
    byte_bad_syncs_ = 0;
    cur_byte_ = 0;
    cur_byte_bits_ = 0;
    cur_blk_len_ = 0;
    prbs_locked_ = false;
    prbs_search_buf_.clear();
}

void FecChain::push_decoded_byte(uint8_t byte) {
    raw_buf_[raw_write_] = byte;
    raw_write_ = (raw_write_ + 1) % RAW_BUF_SIZE;
    if (raw_count_ < RAW_BUF_SIZE) raw_count_++;
    decoded_byte_count_++;

    // We need 204 * 11 = 2244 bytes of serial history for the 12-branch (M=17) Forney deinterleaver
    if (raw_count_ < 2300) return;

    // Logical index of the oldest-available deinterleaved byte: n = decoded_byte_count_ - 1
    uint64_t n = decoded_byte_count_ - 1;
    int branch = static_cast<int>((n + static_cast<uint64_t>(byte_branch_phase_)) % 12);
    int delay = 204 * (11 - branch);
    int idx = (raw_write_ - 1 - delay + RAW_BUF_SIZE) % RAW_BUF_SIZE;
    uint8_t deint_b = raw_buf_[idx];

    if (n < byte_next_read_) return;
    cur_blk_[cur_blk_len_++] = deint_b;
    if (cur_blk_len_ == 204) {
        cur_blk_len_ = 0;
        if (cur_blk_[203] == 0x47) {
            byte_bad_syncs_ = 0;
            handle_tsp_block(cur_blk_.data());
        } else {
            byte_bad_syncs_++;
            if (byte_bad_syncs_ >= 8) {
                byte_synced_ = false;
                prbs_locked_ = false;
                ts_locked_ = false;
                bit_count_ = 0;
                bit_write_ = 0;
                prbs_search_buf_.clear();
                return;
            }
            handle_tsp_block(cur_blk_.data());
        }
    }
}

void FecChain::handle_tsp_block(const uint8_t blk[204]) {
    if (!prbs_locked_) {
        try_lock_prbs_phase(blk);
        return;
    }

    descramble_and_emit(blk, prbs_pkt_idx_);
    prbs_pkt_idx_ = (prbs_pkt_idx_ + 1) % tsp_per_frame_;
}

void FecChain::try_lock_prbs_phase(const uint8_t blk[204]) {
    std::array<uint8_t, 204> copy{};
    std::memcpy(copy.data(), blk, 204);
    prbs_search_buf_.push_back(copy);
    if (prbs_search_buf_.size() > 6) {
        prbs_search_buf_.erase(prbs_search_buf_.begin());
    }
    if (prbs_search_buf_.size() < 3) return;

    // Test every candidate frame packet index for prbs_search_buf_[0]
    for (int p0 = 0; p0 < tsp_per_frame_; ++p0) {
        bool all_ok = true;
        for (size_t k = 0; k < prbs_search_buf_.size(); ++k) {
            int p = (p0 + static_cast<int>(k)) % tsp_per_frame_;
            uint8_t cw[204];
            cw[0] = prbs_search_buf_[k][203];
            for (int b = 0; b < 203; ++b) {
                cw[b + 1] = prbs_search_buf_[k][b] ^ prbs_tables_[p][b];
            }
            if (!rs_.check_syndromes(cw)) {
                all_ok = false;
                break;
            }
        }
        if (all_ok) {
            prbs_locked_ = true;
            ts_locked_ = true;
            prbs_bad_rs_ = 0;
            // Emit buffered packets
            for (size_t k = 0; k < prbs_search_buf_.size(); ++k) {
                int p = (p0 + static_cast<int>(k)) % tsp_per_frame_;
                descramble_and_emit(prbs_search_buf_[k].data(), p);
            }
            prbs_pkt_idx_ = (p0 + static_cast<int>(prbs_search_buf_.size())) % tsp_per_frame_;
            prbs_search_buf_.clear();
            return;
        }
    }
}

void FecChain::descramble_and_emit(const uint8_t blk[204], int pkt_idx_in_frame) {
    uint8_t cw[204];
    cw[0] = blk[203]; // ARIB sync byte moved from end to beginning
    for (int b = 0; b < 203; ++b) {
        cw[b + 1] = blk[b] ^ prbs_tables_[pkt_idx_in_frame][b];
    }

    int corrected = rs_.decode(cw);
    if (corrected >= 0) {
        rs_corrected_bytes_ += static_cast<uint64_t>(corrected);
        prbs_bad_rs_ = 0;
        ts_locked_ = true;
        if (cw[0] == 0x47) {
            ts_packets_++;
            if (ts_cb_) {
                ts_cb_(cw, ts_ud_);
            }
        }
    } else {
        rs_uncorrectable_++;
        prbs_bad_rs_++;
        if (prbs_bad_rs_ >= 16) {
            prbs_locked_ = false;
            ts_locked_ = false;
            prbs_search_buf_.clear();
        }
    }
}

} // namespace isdbt
