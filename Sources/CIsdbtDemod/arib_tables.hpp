#ifndef ARIB_TABLES_HPP
#define ARIB_TABLES_HPP

#include <array>
#include <complex>
#include <cstdint>

namespace isdbt {

// ISDB-T Mode 3 (8K FFT for 13-seg, 1K FFT for 1-seg) constants
constexpr int FFT_SIZE = 1024;
constexpr int SEG0_CARRIERS = 432;
constexpr int DATA_CARRIERS = 384;
constexpr int SP_CARRIERS = 36;
constexpr int TMCC_CARRIERS = 4;
constexpr int AC1_CARRIERS = 8;
constexpr int SEG0_START_ABS = 2592; // 6 * 432
constexpr int DC_LOCAL_IDX = 216;    // carrier 216 is channel center (bin 512 after fftshift)
constexpr int SEG0_BIN_START = (FFT_SIZE / 2) - DC_LOCAL_IDX; // 512 - 216 = 296
constexpr int SYM_PER_FRAME = 204;
constexpr double ISDBT_BASE_FS = 64000000.0 / 63.0; // 1,015,873.015873 Hz (1/8 of 8.126984 MHz)
constexpr double RTL_DEFAULT_FS = 2048000.0;
constexpr double RTL_DEFAULT_IF_HZ = 250000.0;

// TMCC carrier indices within Segment 0 (absolute {2693, 2723, 2878, 2941} - 2592)
constexpr int TMCC_LOCAL[TMCC_CARRIERS] = {101, 131, 286, 349};

// AC1 carrier indices within Segment 0 (absolute {2599, 2681, 2798, 2801, 2818, 2836, 2969, 2999} - 2592)
constexpr int AC1_LOCAL[AC1_CARRIERS] = {7, 89, 206, 209, 226, 244, 377, 407};

// TMCC 16-bit synchronization words (B1..B16)
constexpr uint8_t TMCC_SYNC_EVEN[16] = {0, 0, 1, 1, 0, 1, 0, 1, 1, 1, 1, 0, 1, 1, 1, 0};
constexpr uint8_t TMCC_SYNC_ODD[16]  = {1, 1, 0, 0, 1, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 1};

// BCH(273, 191) generator polynomial vector (k + 1 = 192 bits)
constexpr uint8_t TMCC_BCH_H[192] = {
    1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0,
    1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0,
    1, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 1,
    0, 0, 0, 1, 1, 1, 1, 1, 0, 0, 1, 1, 0, 1, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1,
    0, 1, 1, 1, 0, 1, 1, 1, 0, 0, 1, 0, 1, 1, 1, 1, 1, 0, 1, 0, 0, 0, 0, 1,
    1, 1, 1, 1, 0, 1, 0, 1, 1, 0, 1, 0, 0, 1, 1, 1, 0, 0, 0, 1, 1, 0, 0, 0,
    0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 0, 1,
    1, 1, 1, 1, 0, 1, 1, 0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 1, 1, 0, 0, 0, 0, 1
};

// ARIB STD-B31 Mode 3 frequency randomization permutation (384 entries).
// At TX: randomized[FREQ_PERM_MODE3[i]] = original[i]
// At RX: not_random[i] = randomized[FREQ_PERM_MODE3[i]]
constexpr int FREQ_PERM_MODE3[DATA_CARRIERS] = {
    62, 13, 371, 11, 285, 336, 365, 220, 226, 92, 56, 46, 120, 175, 298, 352, 172, 235, 53, 164, 368, 187, 125, 82,
    5, 45, 173, 258, 135, 182, 141, 273, 126, 264, 286, 88, 233, 61, 249, 367, 310, 179, 155, 57, 123, 208, 14, 227,
    100, 311, 205, 79, 184, 185, 328, 77, 115, 277, 112, 20, 199, 178, 143, 152, 215, 204, 139, 234, 358, 192, 309, 183,
    81, 129, 256, 314, 101, 43, 97, 324, 142, 157, 90, 214, 102, 29, 303, 363, 261, 31, 22, 52, 305, 301, 293, 177,
    116, 296, 85, 196, 191, 114, 58, 198, 16, 167, 145, 119, 245, 113, 295, 193, 232, 17, 108, 283, 246, 64, 237, 189,
    128, 373, 302, 320, 239, 335, 356, 39, 347, 351, 73, 158, 276, 243, 99, 38, 287, 3, 330, 153, 315, 117, 289, 213,
    210, 149, 383, 337, 339, 151, 241, 321, 217, 30, 334, 161, 322, 49, 176, 359, 12, 346, 60, 28, 229, 265, 288, 225,
    382, 59, 181, 170, 319, 341, 86, 251, 133, 344, 361, 109, 44, 369, 268, 257, 323, 55, 317, 381, 121, 360, 260, 275,
    190, 19, 63, 18, 248, 9, 240, 211, 150, 230, 332, 231, 71, 255, 350, 355, 83, 87, 154, 218, 138, 269, 348, 130,
    160, 278, 377, 216, 236, 308, 223, 254, 25, 98, 300, 201, 137, 219, 36, 325, 124, 66, 353, 169, 21, 35, 107, 50,
    106, 333, 326, 262, 252, 271, 263, 372, 136, 0, 366, 206, 159, 122, 188, 6, 284, 96, 26, 200, 197, 186, 345, 340,
    349, 103, 84, 228, 212, 2, 67, 318, 1, 74, 342, 166, 194, 33, 68, 267, 111, 118, 140, 195, 105, 202, 291, 259,
    23, 171, 65, 281, 24, 165, 8, 94, 222, 331, 34, 238, 364, 376, 266, 89, 80, 253, 163, 280, 247, 4, 362, 379,
    290, 279, 54, 78, 180, 72, 316, 282, 131, 207, 343, 370, 306, 221, 132, 7, 148, 299, 168, 224, 48, 47, 357, 313,
    75, 104, 70, 147, 40, 110, 374, 69, 146, 37, 375, 354, 174, 41, 32, 304, 307, 312, 15, 272, 134, 242, 203, 209,
    380, 162, 297, 327, 10, 93, 42, 250, 156, 338, 292, 144, 378, 294, 329, 127, 270, 76, 95, 91, 244, 274, 27, 51
};

// Bit interleaver RX delays (bit b = 0 is LSB, b = m-1 is MSB)
// At TX: LSB gets max delay (120). At RX: MSB gets max delay (120) so total delay per bit = 120.
constexpr int BIT_DELAY_QPSK[2] = {0, 120};
constexpr int BIT_DELAY_16QAM[4] = {0, 40, 80, 120};
constexpr int BIT_DELAY_64QAM[6] = {0, 24, 48, 72, 96, 120};

// Puncturing patterns (pairs of X_i, Y_i; length = 2*k)
constexpr uint8_t PUNCTURE_1_2[2]  = {1, 1};
constexpr uint8_t PUNCTURE_2_3[4]  = {1, 1, 0, 1};
constexpr uint8_t PUNCTURE_3_4[6]  = {1, 1, 0, 1, 1, 0};
constexpr uint8_t PUNCTURE_5_6[10] = {1, 1, 0, 1, 1, 0, 0, 1, 1, 0};
constexpr uint8_t PUNCTURE_7_8[14] = {1, 1, 0, 1, 0, 1, 0, 1, 1, 0, 0, 1, 1, 0};

struct PunctureInfo {
    int k;
    int n;
    const uint8_t *pattern;
};

inline PunctureInfo get_puncture_info(int rate_idx) {
    switch (rate_idx) {
        case 0: return {1, 2, PUNCTURE_1_2};
        case 1: return {2, 3, PUNCTURE_2_3};
        case 2: return {3, 4, PUNCTURE_3_4};
        case 3: return {5, 6, PUNCTURE_5_6};
        case 4: return {7, 8, PUNCTURE_7_8};
        default: return {2, 3, PUNCTURE_2_3};
    }
}

// TSPs per OFDM frame for 1 segment in Mode 3
inline int tsps_per_frame(int mod_bits, int rate_idx) {
    // 1 seg, Mode 3: 384 data carriers/sym * 204 symbols = 78336 symbols/frame
    // coded bits = 78336 * mod_bits
    // info bits = coded_bits * k / n
    // TSPs (204 bytes = 1632 bits) = info_bits / 1632 = 48 * mod_bits * k / n
    PunctureInfo p = get_puncture_info(rate_idx);
    return (48 * mod_bits * p.k) / p.n;
}

inline bool is_tmcc_local(int c) {
    for (int i = 0; i < TMCC_CARRIERS; ++i) {
        if (TMCC_LOCAL[i] == c) return true;
    }
    return false;
}

inline bool is_ac1_local(int c) {
    for (int i = 0; i < AC1_CARRIERS; ++i) {
        if (AC1_LOCAL[i] == c) return true;
    }
    return false;
}

struct AribTables {
    std::array<float, SEG0_CARRIERS> w_seg0{};
    std::array<std::array<int, DATA_CARRIERS>, 4> data_carriers{};
    std::array<int, DATA_CARRIERS> inv_freq_perm{};

    AribTables() {
        // Generate SP/TMCC/AC PRBS across full 5617 active carriers of 13-seg Mode 3
        uint32_t reg = (1u << 11) - 1u;
        for (int k = 0; k < 5617; ++k) {
            uint32_t aux = reg & 1u;
            uint32_t fb = ((reg >> 2) ^ reg) & 1u;
            reg = (reg >> 1) | (fb << 10);
            float val = aux ? (-4.0f / 3.0f) : (4.0f / 3.0f);
            if (k >= SEG0_START_ABS && k < SEG0_START_ABS + SEG0_CARRIERS) {
                w_seg0[k - SEG0_START_ABS] = val;
            }
        }

        // Build data carrier index map for each sym_mod4 in {0,1,2,3}
        for (int m = 0; m < 4; ++m) {
            int out_idx = 0;
            for (int c = 0; c < SEG0_CARRIERS; ++c) {
                if ((c % 12) == (3 * m)) continue; // SP
                if (is_tmcc_local(c)) continue;
                if (is_ac1_local(c)) continue;
                if (out_idx < DATA_CARRIERS) {
                    data_carriers[m][out_idx++] = c;
                }
            }
        }

        // Inverse of FREQ_PERM_MODE3
        for (int i = 0; i < DATA_CARRIERS; ++i) {
            inv_freq_perm[FREQ_PERM_MODE3[i]] = i;
        }
    }

    static const AribTables &instance() {
        static const AribTables tbl;
        return tbl;
    }
};

} // namespace isdbt

#endif // ARIB_TABLES_HPP
