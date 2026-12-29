#include "../../Sources/CIsdbtDemod/dsp_internal.hpp"
#include "../../Sources/CIsdbtDemod/include/isdbt_demod.h"

#include <Accelerate/Accelerate.h>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <random>
#include <vector>

using namespace isdbt;

namespace {

constexpr double TWO_PI = 6.28318530717958647692;

static inline uint8_t parity7(uint8_t x) {
    x ^= x >> 4;
    x ^= x >> 2;
    x ^= x >> 1;
    return x & 1;
}

static uint8_t clock_prbs_byte(uint16_t &reg) {
    uint8_t out = 0;
    for (int i = 0; i < 8; ++i) {
        uint16_t fb = ((reg >> 13) ^ (reg >> 14)) & 1u;
        reg = static_cast<uint16_t>(((reg << 1) | fb) & 0x7FFFu);
        out = static_cast<uint8_t>((out << 1) | fb);
    }
    return out;
}

// Build a deterministic sequence of 188-byte MPEG-2 TS packets
static std::array<uint8_t, 188> make_ts_packet(uint32_t seq) {
    std::array<uint8_t, 188> pkt{};
    pkt[0] = 0x47;
    pkt[1] = 0x01; // PID = 0x0101
    pkt[2] = 0x01;
    pkt[3] = static_cast<uint8_t>(0x10 | (seq & 0x0F));
    pkt[4] = static_cast<uint8_t>((seq >> 24) & 0xFF);
    pkt[5] = static_cast<uint8_t>((seq >> 16) & 0xFF);
    pkt[6] = static_cast<uint8_t>((seq >> 8) & 0xFF);
    pkt[7] = static_cast<uint8_t>(seq & 0xFF);
    for (int i = 8; i < 188; ++i) {
        pkt[i] = static_cast<uint8_t>((seq * 37u + static_cast<uint32_t>(i) * 13u + 0x5Au) & 0xFFu);
    }
    return pkt;
}

struct LoopbackTx {
    int rate_idx;
    int ti_len;
    int tsp_per_frame;
    ReedSolomon204_188 rs;
    FFTSetup fft_setup;

    // Byte interleaver FIFOs (branch j delayed by 17*j)
    std::array<std::vector<uint8_t>, 12> bi_fifo;
    std::array<int, 12> bi_pos{};
    uint64_t bi_idx = 0;

    // Convolutional encoder state (6 previous bits [D^1..D^6])
    uint8_t conv_state = 0;
    int punc_idx = 0;

    // Bit interleaver (QPSK: TX delays bit 0 (LSB) by 120, bit 1 (MSB) by 0)
    std::vector<uint8_t> bit_fifo0;
    int bit_pos0 = 0;

    // Time interleaver (384 carriers; carrier i delayed by I * (5*i % 96))
    std::array<std::vector<Complex>, DATA_CARRIERS> ti_fifo;
    std::array<int, DATA_CARRIERS> ti_pos{};

    // TMCC DBPSK state
    std::array<Complex, TMCC_CARRIERS> tmcc_phase;
    int frame_idx = 0;

    // Bit buffer
    std::vector<uint8_t> coded_bits;

    explicit LoopbackTx(int r_idx, int ti) : rate_idx(r_idx), ti_len(ti) {
        tsp_per_frame = tsps_per_frame(2, rate_idx); // QPSK
        fft_setup = vDSP_create_fftsetup(10, kFFTRadix2);
        for (int j = 0; j < 12; ++j) {
            bi_fifo[j].assign(static_cast<size_t>(17 * j), 0);
        }
        bit_fifo0.assign(120, 0);
        for (int i = 0; i < DATA_CARRIERS; ++i) {
            int mi = (5 * i) % 96;
            int delay = ti_len * mi;
            ti_fifo[i].assign(static_cast<size_t>(delay), Complex(0.0f, 0.0f));
        }
        tmcc_phase.fill(Complex(4.0f / 3.0f, 0.0f));
    }

    ~LoopbackTx() {
        vDSP_destroy_fftsetup(fft_setup);
    }

    std::array<uint8_t, SYM_PER_FRAME> build_tmcc_bits(bool odd) const {
        std::array<uint8_t, SYM_PER_FRAME> bits{};
        bits[0] = 0; // reference
        for (int i = 0; i < 16; ++i) {
            bits[1 + i] = odd ? TMCC_SYNC_ODD[i] : TMCC_SYNC_EVEN[i];
        }
        // B17..19 segment type = 111
        bits[17] = bits[18] = bits[19] = 1;
        // B20..21 sys_id = 00 (ISDB-T)
        bits[20] = bits[21] = 0;
        // B26 EWS = 0, B27 partial = 1
        bits[26] = 0;
        bits[27] = 1;
        // Layer A: QPSK = 001
        bits[28] = 0; bits[29] = 0; bits[30] = 1;
        // Code rate
        bits[31] = (rate_idx >> 2) & 1;
        bits[32] = (rate_idx >> 1) & 1;
        bits[33] = rate_idx & 1;
        // Time interleaving (0->0, 1->1, 2->2, 4->3)
        int il_code = (ti_len == 4) ? 3 : ti_len;
        bits[34] = (il_code >> 2) & 1;
        bits[35] = (il_code >> 1) & 1;
        bits[36] = il_code & 1;
        // Num segments = 1
        bits[37] = 0; bits[38] = 0; bits[39] = 0; bits[40] = 1;
        // Layer B/C unused = 111 / 111 / 111 / 1111
        for (int off : {41, 54}) {
            for (int k = 0; k < 13; ++k) bits[off + k] = 1;
        }
        TmccDecoder::encode_bch(bits.data());
        return bits;
    }

    void encode_frame(
        std::vector<Complex> &out_baseband,
        std::vector<std::array<uint8_t, 188>> &sent_pkts,
        uint32_t &pkt_seq
    ) {
        const auto &tbl = AribTables::instance();
        PunctureInfo punc = get_puncture_info(rate_idx);
        int pat_len = 2 * punc.k;

        // 1. Generate tsp_per_frame_ packets -> RS(204,188) -> PRBS -> Byte Interleaver -> Conv -> Puncture
        uint16_t prbs = 0x00A9;
        coded_bits.clear();
        coded_bits.reserve(static_cast<size_t>(DATA_CARRIERS * 2 * SYM_PER_FRAME));

        for (int p = 0; p < tsp_per_frame; ++p) {
            auto msg = make_ts_packet(pkt_seq++);
            sent_pkts.push_back(msg);

            uint8_t cw[204];
            rs.encode(msg.data(), cw);

            // ARIB energy dispersal: bytes [1..203] XORed with PRBS and placed at [0..202], sync (0x47) at [203]
            uint8_t blk[204];
            for (int b = 0; b < 203; ++b) {
                blk[b] = static_cast<uint8_t>(cw[b + 1] ^ clock_prbs_byte(prbs));
            }
            (void)clock_prbs_byte(prbs); // clock 8 bits for sync
            blk[203] = cw[0]; // 0x47 at end

            // Byte interleaver + Convolutional encoder + Puncturer
            for (int b = 0; b < 204; ++b) {
                int branch = static_cast<int>(bi_idx % 12);
                bi_idx++;
                int cap = static_cast<int>(bi_fifo[branch].size());
                uint8_t out_b = blk[b];
                if (cap > 0) {
                    int pos = bi_pos[branch];
                    out_b = bi_fifo[branch][pos];
                    bi_fifo[branch][pos] = blk[b];
                    bi_pos[branch] = (pos + 1) % cap;
                }

                // Feed MSB-first into K=7 encoder
                for (int bit_i = 7; bit_i >= 0; --bit_i) {
                    uint8_t in_bit = (out_b >> bit_i) & 1;
                    uint8_t reg = static_cast<uint8_t>((in_bit << 6) | conv_state);
                    conv_state = static_cast<uint8_t>(reg >> 1);
                    uint8_t x = parity7(reg & 0171);
                    uint8_t y = parity7(reg & 0133);
                    if (punc.pattern[punc_idx]) coded_bits.push_back(x);
                    punc_idx = (punc_idx + 1) % pat_len;
                    if (punc.pattern[punc_idx]) coded_bits.push_back(y);
                    punc_idx = (punc_idx + 1) % pat_len;
                }
            }
        }

        // Exact number of coded bits per frame = 204 * 384 * 2 = 156672
        auto tmcc_bits = build_tmcc_bits((frame_idx & 1) == 1);
        frame_idx++;

        constexpr float INV_SQRT2 = 0.7071067811865475f;
        std::array<float, FFT_SIZE> ifft_re{};
        std::array<float, FFT_SIZE> ifft_im{};

        size_t bit_cursor = 0;
        for (int sym = 0; sym < SYM_PER_FRAME; ++sym) {
            int m = sym & 3;

            // Bit interleave + QPSK map for 384 carriers
            std::array<Complex, DATA_CARRIERS> mapped{};
            for (int i = 0; i < DATA_CARRIERS; ++i) {
                // MSB (b1) first, LSB (b0) second
                uint8_t b1 = coded_bits[bit_cursor++];
                uint8_t b0 = coded_bits[bit_cursor++];
                // TX delays LSB (b0) by 120, MSB (b1) by 0
                uint8_t b0_del = bit_fifo0[bit_pos0];
                bit_fifo0[bit_pos0] = b0;
                bit_pos0 = (bit_pos0 + 1) % 120;
                float re = b1 ? -INV_SQRT2 : INV_SQRT2;
                float im = b0_del ? -INV_SQRT2 : INV_SQRT2;
                mapped[i] = Complex(re, im);
            }

            // Time interleave
            std::array<Complex, DATA_CARRIERS> ti_out{};
            for (int i = 0; i < DATA_CARRIERS; ++i) {
                int cap = static_cast<int>(ti_fifo[i].size());
                if (cap == 0) {
                    ti_out[i] = mapped[i];
                } else {
                    int pos = ti_pos[i];
                    ti_out[i] = ti_fifo[i][pos];
                    ti_fifo[i][pos] = mapped[i];
                    ti_pos[i] = (pos + 1) % cap;
                }
            }

            // Frequency interleave + insert SP / TMCC / AC1
            std::array<Complex, SEG0_CARRIERS> seg{};
            const auto &cmap = tbl.data_carriers[m];
            for (int i = 0; i < DATA_CARRIERS; ++i) {
                seg[cmap[FREQ_PERM_MODE3[i]]] = ti_out[i];
            }
            for (int p = 0; p < SP_CARRIERS; ++p) {
                int c = 12 * p + 3 * m;
                seg[c] = Complex(tbl.w_seg0[c], 0.0f);
            }
            // DBPSK TMCC modulation
            for (int k = 0; k < TMCC_CARRIERS; ++k) {
                if (tmcc_bits[sym] == 1) {
                    tmcc_phase[k] = -tmcc_phase[k];
                }
                seg[TMCC_LOCAL[k]] = tmcc_phase[k];
            }
            for (int k = 0; k < AC1_CARRIERS; ++k) {
                int c = AC1_LOCAL[k];
                seg[c] = Complex(tbl.w_seg0[c], 0.0f);
            }

            // Map Segment 0 to FFT bins (fftshift inverted)
            std::array<Complex, FFT_SIZE> spec{};
            for (int c = 0; c < SEG0_CARRIERS; ++c) {
                int shifted_idx = SEG0_BIN_START + c; // 296..727 (DC at 512)
                int fft_bin = (shifted_idx + FFT_SIZE / 2) % FFT_SIZE;
                spec[fft_bin] = seg[c];
            }

            for (int i = 0; i < FFT_SIZE; ++i) {
                ifft_re[i] = spec[i].real();
                ifft_im[i] = spec[i].imag();
            }
            DSPSplitComplex split{ifft_re.data(), ifft_im.data()};
            vDSP_fft_zip(fft_setup, &split, 1, 10, FFT_INVERSE);

            constexpr float SCALE = 1.0f / static_cast<float>(FFT_SIZE);
            constexpr int GI = 128; // GI 1/8
            // Append cyclic prefix (last 128 samples)
            for (int k = FFT_SIZE - GI; k < FFT_SIZE; ++k) {
                out_baseband.emplace_back(ifft_re[k] * SCALE, ifft_im[k] * SCALE);
            }
            for (int k = 0; k < FFT_SIZE; ++k) {
                out_baseband.emplace_back(ifft_re[k] * SCALE, ifft_im[k] * SCALE);
            }
        }
    }
};

struct RxCollector {
    std::vector<std::array<uint8_t, 188>> rx_pkts;
    static void on_ts(const uint8_t *pkt, void *ud) {
        auto *self = static_cast<RxCollector *>(ud);
        std::array<uint8_t, 188> copy{};
        std::memcpy(copy.data(), pkt, 188);
        self->rx_pkts.push_back(copy);
    }
};

static bool run_case(const char *name, int rate_idx, int ti_len, double cfo_hz, double sco_ppm, double snr_db) {
    printf("=== Test: %s (rate_idx=%d, I=%d, CFO=%.0f Hz, SCO=%.0f ppm, SNR=%.1f dB) ===\n",
           name, rate_idx, ti_len, cfo_hz, sco_ppm, snr_db);

    LoopbackTx tx(rate_idx, ti_len);
    // Sanity check TMCC BCH encoder/decoder
    auto tmcc_test = tx.build_tmcc_bits(false);
    if (!TmccDecoder::check_bch(tmcc_test.data())) {
        printf("FAIL: TMCC BCH check failed!\n");
        return false;
    }

    // Generate 16 OFDM frames (~3.7 seconds, enough for full I=4 time interleaving + sync + verification)
    std::vector<Complex> baseband;
    std::vector<std::array<uint8_t, 188>> sent_pkts;
    uint32_t seq = 1;
    for (int f = 0; f < 16; ++f) {
        tx.encode_frame(baseband, sent_pkts, seq);
    }

    // Compute signal RMS
    double sig_pow = 0.0;
    for (const auto &s : baseband) sig_pow += std::norm(s);
    sig_pow /= static_cast<double>(baseband.size());
    double sig_rms = std::sqrt(sig_pow);

    // Resample baseband (ISDBT_BASE_FS) -> 2,048,000 Hz with +250 kHz IF + CFO + SCO + AWGN
    const double out_fs = RTL_DEFAULT_FS;
    const double in_fs_actual = ISDBT_BASE_FS * (1.0 + sco_ppm * 1e-6);
    const double ratio = in_fs_actual / out_fs; // baseband samples per RTL sample
    const double freq_shift = RTL_DEFAULT_IF_HZ + cfo_hz;

    size_t out_len = static_cast<size_t>((baseband.size() - 4) / ratio);
    std::mt19937 rng(42);
    std::normal_distribution<float> gauss(0.0f, 1.0f);
    double noise_std = sig_rms * std::pow(10.0, -snr_db / 20.0) / std::sqrt(2.0);
    // Scale to ~0.22 full-scale RMS (plenty of headroom for OFDM PAPR)
    double gain = 0.22 / sig_rms;

    std::vector<uint8_t> iq_u8(out_len * 2);
    double phase = 0.0;
    double dphase = TWO_PI * freq_shift / out_fs;
    for (size_t i = 0; i < out_len; ++i) {
        double pos = i * ratio;
        size_t idx = static_cast<size_t>(pos);
        float mu = static_cast<float>(pos - idx);
        Complex s = baseband[idx] * (1.0f - mu) + baseband[idx + 1] * mu;
        phase += dphase;
        if (phase > M_PI) phase -= TWO_PI;
        Complex rot(static_cast<float>(std::cos(phase)), static_cast<float>(std::sin(phase)));
        Complex noisy = s * rot + Complex(static_cast<float>(gauss(rng) * noise_std),
                                          static_cast<float>(gauss(rng) * noise_std));
        float re = std::clamp(static_cast<float>(noisy.real() * gain * 127.5 + 127.5), 0.0f, 255.0f);
        float im = std::clamp(static_cast<float>(noisy.imag() * gain * 127.5 + 127.5), 0.0f, 255.0f);
        iq_u8[2 * i] = static_cast<uint8_t>(std::lround(re));
        iq_u8[2 * i + 1] = static_cast<uint8_t>(std::lround(im));
    }

    // Run demodulator
    IsdbtDemodContext *demod = isdbt_demod_create();
    isdbt_demod_configure_input(demod, RTL_DEFAULT_FS, RTL_DEFAULT_IF_HZ);
    RxCollector rx;
    isdbt_demod_set_ts_callback(demod, &RxCollector::on_ts, &rx);

    // Feed in RTL-SDR-sized chunks (131072 bytes = 65536 IQ samples)
    constexpr size_t CHUNK = 131072;
    for (size_t off = 0; off < iq_u8.size(); off += CHUNK) {
        size_t n = std::min(CHUNK, iq_u8.size() - off);
        isdbt_demod_feed_iq_u8(demod, iq_u8.data() + off, n);
    }

    IsdbtStatus st{};
    isdbt_demod_get_status(demod, &st);
    isdbt_demod_destroy(demod);

    printf("  Status: ofdm=%d tmcc=%d ts=%d GI=1/%d mod=%d rate=%d/%d I=%d SNR=%.1fdB MER=%.1fdB CFO=%.0fHz SCO=%.1fppm pkts=%llu rs_corr=%llu rs_bad=%llu\n",
           st.ofdm_locked, st.tmcc_locked, st.ts_locked, st.guard_interval_denom,
           st.modulation, st.code_rate_num, st.code_rate_den, st.time_interleaving,
           st.snr_db, st.mer_db, st.cfo_hz, st.sco_ppm,
           static_cast<unsigned long long>(st.ts_packets),
           static_cast<unsigned long long>(st.rs_corrected_bytes),
           static_cast<unsigned long long>(st.rs_uncorrectable));

    if (!st.ofdm_locked || !st.tmcc_locked || !st.ts_locked) {
        printf("FAIL: Lock incomplete!\n");
        return false;
    }

    PunctureInfo punc = get_puncture_info(rate_idx);
    if (st.guard_interval_denom != 8 || st.modulation != ISDBT_MOD_QPSK ||
        st.code_rate_num != punc.k || st.code_rate_den != punc.n ||
        st.time_interleaving != ti_len) {
        printf("FAIL: TMCC parameters mismatch!\n");
        return false;
    }

    // Verify bit-for-bit match of recovered TS packets against sent_pkts
    size_t matched = 0;
    size_t mismatched = 0;
    for (const auto &rp : rx.rx_pkts) {
        uint32_t s = (uint32_t(rp[4]) << 24) | (uint32_t(rp[5]) << 16) | (uint32_t(rp[6]) << 8) | rp[7];
        if (s >= 1 && s <= sent_pkts.size() && rp == sent_pkts[s - 1]) {
            matched++;
        } else {
            mismatched++;
        }
    }

    printf("  TS verification: matched=%zu mismatched=%zu (total rx=%zu)\n", matched, mismatched, rx.rx_pkts.size());
    bool pass = (matched >= 100 && mismatched == 0 && st.rs_uncorrectable == 0);
    printf(pass ? "  PASS!\n\n" : "  FAIL!\n\n");
    return pass;
}

} // namespace

int main() {
    bool ok1 = run_case("QPSK 2/3 I=4 (Japan standard)", 1, 4, 22000.0, 35.0, 15.0);
    bool ok2 = run_case("QPSK 1/2 I=2", 0, 2, -18000.0, -25.0, 15.0);
    return (ok1 && ok2) ? 0 : 1;
}
