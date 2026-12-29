#include "dsp_internal.hpp"

#include <cmath>
#include <cstring>

namespace isdbt {

TmccDecoder::TmccDecoder() {
    reset();
}

void TmccDecoder::reset() {
    prev_sym_.fill(Complex(0.0f, 0.0f));
    has_prev_ = false;
    bits_.fill(0);
    since_last_ok_ = 204;
    missed_frames_ = 0;
    params_ = TmccParams{};
}

// Compute BCH(273, 191) syndrome on 204-bit TMCC frame (bits[20..203] padded with 89 leading zeros)
bool TmccDecoder::check_bch(const uint8_t bits[SYM_PER_FRAME]) {
    uint8_t large[273];
    std::memset(large, 0, 89);
    std::memcpy(large + 89, bits + 20, 184);

    // Check parity matrix rows (82 parity checks)
    for (int j = 0; j < 82; ++j) {
        int acc = 0;
        for (int i = 0; i < 192; ++i) {
            acc ^= (large[i + j] & TMCC_BCH_H[i]);
        }
        if (acc & 1) return false;
    }
    return true;
}

// Systematic BCH(273, 191) encoder matching TMCC_BCH_H (for loopback test TX)
void TmccDecoder::encode_bch(uint8_t bits[SYM_PER_FRAME]) {
    // Parity check eq: sum_{i=0..191} large[i+j] * H[i] == 0 (mod 2)
    // Wait: TMCC_BCH_H is the reciprocal generator polynomial g(x) of degree 82?
    // Let's solve sequentially from the end or check: in BCH(273,191),
    // syndrome_j = sum_{i=0..191} large[i+j] * H[i] has H[191] == 1!
    // Wait: if H is the parity check polynomial h(x), then codeword c(x) * h(x) mod (x^273 - 1) = 0,
    // which means for each shift j=0..81, large[191+j] is determined directly because H[191] == 1!
    // Let's verify: large[191 + j] = sum_{i=0..190} large[i + j] * H[i] (mod 2)!
    uint8_t large[273];
    std::memset(large, 0, 89);
    std::memcpy(large + 89, bits + 20, 102); // info bits at large[89..190]
    for (int j = 0; j < 82; ++j) {
        int acc = 0;
        for (int i = 0; i < 191; ++i) {
            acc ^= (large[i + j] & TMCC_BCH_H[i]);
        }
        large[191 + j] = static_cast<uint8_t>(acc & 1);
    }
    // Copy computed 82 parity bits back to bits[122..203]
    std::memcpy(bits + 122, large + 191, 82);
}

bool TmccDecoder::process_symbol(const Complex tmcc_carriers[TMCC_CARRIERS], const float tmcc_csi[TMCC_CARRIERS]) {
    if (!has_prev_) {
        for (int k = 0; k < TMCC_CARRIERS; ++k) prev_sym_[k] = tmcc_carriers[k];
        has_prev_ = true;
        return false;
    }

    // Maximal-ratio combined DBPSK across the 4 TMCC carriers
    float sum_re = 0.0f;
    for (int k = 0; k < TMCC_CARRIERS; ++k) {
        Complex diff = tmcc_carriers[k] * std::conj(prev_sym_[k]);
        float w = (tmcc_csi[k] > 1e-6f) ? tmcc_csi[k] : 1.0f;
        sum_re += diff.real() * w;
        prev_sym_[k] = tmcc_carriers[k];
    }

    // Shift 204-bit window left by 1
    std::memmove(bits_.data(), bits_.data() + 1, SYM_PER_FRAME - 1);
    bits_[SYM_PER_FRAME - 1] = (sum_re >= 0.0f) ? 0 : 1;

    bool frame_end = false;
    if (params_.locked) {
        params_.sym_in_frame = (params_.sym_in_frame + 1) % SYM_PER_FRAME;
    }

    if (since_last_ok_ >= 203) {
        // Check 16-bit sync word at bits_[1..16] (compare [1..15] vs sync[0..14] or [1..16] vs sync[0..15])
        bool match_even = true;
        bool match_odd = true;
        for (int i = 0; i < 16; ++i) {
            if (bits_[1 + i] != TMCC_SYNC_EVEN[i]) match_even = false;
            if (bits_[1 + i] != TMCC_SYNC_ODD[i]) match_odd = false;
        }
        if (match_even || match_odd) {
            if (check_bch(bits_.data())) {
                if (parse_params()) {
                    params_.locked = true;
                    params_.frame_parity = match_odd ? 1 : 0;
                    params_.sym_in_frame = SYM_PER_FRAME - 1; // this symbol is 203; next is 0
                    since_last_ok_ = 0;
                    missed_frames_ = 0;
                    frame_end = true;
                }
            }
        }
    }

    if (!frame_end) {
        since_last_ok_++;
        if (params_.locked && since_last_ok_ > 204 * 4) {
            missed_frames_++;
            if (missed_frames_ > 4) {
                params_.locked = false;
            }
        }
    }

    params_.frame_end = frame_end;
    return frame_end;
}

bool TmccDecoder::parse_params() {
    // Verify system ID (bits 20..21 == 00 for ISDB-T)
    int sys_id = (bits_[20] << 1) | bits_[21];
    if (sys_id != 0) return false;

    int ews = bits_[26];
    int partial = bits_[27];

    int mod_code = (bits_[28] << 2) | (bits_[29] << 1) | bits_[30];
    int rate_code = (bits_[31] << 2) | (bits_[32] << 1) | bits_[33];
    int il_code = (bits_[34] << 2) | (bits_[35] << 1) | bits_[36];
    int n_seg = (bits_[37] << 3) | (bits_[38] << 2) | (bits_[39] << 1) | bits_[40];

    int mod = 0, mod_bits = 0;
    switch (mod_code) {
        case 1: mod = ISDBT_MOD_QPSK; mod_bits = 2; break;
        case 2: mod = ISDBT_MOD_16QAM; mod_bits = 4; break;
        case 3: mod = ISDBT_MOD_64QAM; mod_bits = 6; break;
        default: return false;
    }

    int rate_idx = 0, rnum = 1, rden = 2;
    switch (rate_code) {
        case 0: rate_idx = 0; rnum = 1; rden = 2; break;
        case 1: rate_idx = 1; rnum = 2; rden = 3; break;
        case 2: rate_idx = 2; rnum = 3; rden = 4; break;
        case 3: rate_idx = 3; rnum = 5; rden = 6; break;
        case 4: rate_idx = 4; rnum = 7; rden = 8; break;
        default: return false;
    }

    int ti = 0;
    switch (il_code) {
        case 0: ti = 0; break;
        case 1: ti = 1; break;
        case 2: ti = 2; break;
        case 3: ti = 4; break;
        default: return false;
    }

    if (n_seg < 1 || n_seg > 13) return false;

    params_.ews_flag = ews;
    params_.partial_reception = partial;
    params_.modulation = mod;
    params_.mod_bits = mod_bits;
    params_.code_rate_idx = rate_idx;
    params_.code_rate_num = rnum;
    params_.code_rate_den = rden;
    params_.time_interleaving = ti;
    params_.num_segments = n_seg;
    return true;
}

} // namespace isdbt
