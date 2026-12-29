#ifndef DSP_INTERNAL_HPP
#define DSP_INTERNAL_HPP

#include "arib_tables.hpp"
#include "include/isdbt_demod.h"

#include <array>
#include <complex>
#include <cstdint>
#include <functional>
#include <vector>

namespace isdbt {

using Complex = std::complex<float>;

struct TmccParams {
    bool locked = false;
    bool frame_end = false;   // true on symbol 203 (next symbol is 0)
    int sym_in_frame = 0;     // 0..203
    int frame_parity = 0;     // 0 even, 1 odd
    int modulation = 0;       // 1=QPSK, 2=16QAM, 3=64QAM
    int mod_bits = 2;         // 2, 4, 6
    int code_rate_idx = 1;    // 0=1/2, 1=2/3, 2=3/4, 3=5/6, 4=7/8
    int code_rate_num = 2;
    int code_rate_den = 3;
    int time_interleaving = 4; // Mode 3: 0, 1, 2, 4
    int num_segments = 1;
    int partial_reception = 1;
    int ews_flag = 0;
};

struct OfdmSymbol {
    std::array<Complex, SEG0_CARRIERS> eq{};      // Equalized carriers 0..431
    std::array<float, SEG0_CARRIERS> csi{};       // Channel state info |H[c]|^2
    std::array<Complex, TMCC_CARRIERS> tmcc_raw{}; // Raw TMCC carriers (for DBPSK)
    std::array<float, TMCC_CARRIERS> tmcc_csi{};
    int sym_mod4 = 0;
    float mer_db = 0.0f;
    float snr_db = 0.0f;
};

class TmccDecoder {
public:
    TmccDecoder();
    void reset();
    // Process one equalized OFDM symbol; returns true if frame just ended (next symbol is sym 0)
    bool process_symbol(const Complex tmcc_carriers[TMCC_CARRIERS], const float tmcc_csi[TMCC_CARRIERS]);
    const TmccParams &params() const { return params_; }
    // Verify BCH parity check on a 204-bit frame (public for loopback TX/tests)
    static bool check_bch(const uint8_t bits[SYM_PER_FRAME]);
    static void encode_bch(uint8_t bits[SYM_PER_FRAME]);

private:
    bool parse_params();
    std::array<Complex, TMCC_CARRIERS> prev_sym_{};
    bool has_prev_ = false;
    std::array<uint8_t, SYM_PER_FRAME> bits_{};
    int since_last_ok_ = 204;
    int missed_frames_ = 0;
    TmccParams params_{};
};

class ReedSolomon204_188 {
public:
    ReedSolomon204_188();
    // Encode 188-byte msg -> 204-byte codeword (msg copied to [0..187], parity at [188..203])
    void encode(const uint8_t msg[188], uint8_t out[204]) const;
    // Decode 204-byte codeword in-place; returns number of corrected bytes (>=0), or -1 if uncorrectable
    int decode(uint8_t cw[204]) const;
    // Fast check if codeword has all-zero syndromes
    bool check_syndromes(const uint8_t cw[204]) const;

private:
    uint8_t gf_mul(uint8_t a, uint8_t b) const;
    uint8_t gf_div(uint8_t a, uint8_t b) const;
    uint8_t gf_inv(uint8_t a) const;

    std::array<uint8_t, 512> exp_{};
    std::array<uint8_t, 256> log_{};
    std::array<uint8_t, 17> gen_{}; // degree 16 generator polynomial, gen_[0]*x^16 + ... + gen_[16]
};

class ViterbiK7 {
public:
    ViterbiK7();
    void reset();
    // Feed one pair of soft bits (llr_x, llr_y), positive => 0, negative => 1, 0 => erasure.
    // Returns true and writes decoded bit (0/1) if traceback output is ready.
    bool step(float llr_x, float llr_y, uint8_t &out_bit);

private:
    static constexpr int NUM_STATES = 64;
    static constexpr int TRACEBACK = 64;
    std::array<float, NUM_STATES> metric_{};
    std::array<float, NUM_STATES> next_metric_{};
    // History of winning predecessor state & decoded bit
    std::array<std::array<uint8_t, NUM_STATES>, TRACEBACK> prev_state_{};
    std::array<std::array<uint8_t, NUM_STATES>, TRACEBACK> prev_bit_{};
    // Transition tables: for prev_state s, input bit b -> (next_state, out_x, out_y)
    std::array<std::array<uint8_t, 2>, NUM_STATES> trans_next_{};
    std::array<std::array<float, 2>, NUM_STATES> trans_x_{}; // +1 for 0, -1 for 1
    std::array<std::array<float, 2>, NUM_STATES> trans_y_{};
    int hist_pos_ = 0;
    int steps_ = 0;
};

class FecChain {
public:
    FecChain();
    void reset();
    void configure(int mod_bits, int code_rate_idx, int time_interleaving);
    void set_ts_callback(IsdbtTsCallback cb, void *userdata);
    void process_symbol(const OfdmSymbol &sym, bool is_frame_start);

    bool ts_locked() const { return ts_locked_; }
    uint64_t ts_packets() const { return ts_packets_; }
    uint64_t rs_corrected_bytes() const { return rs_corrected_bytes_; }
    uint64_t rs_uncorrectable() const { return rs_uncorrectable_; }
    float bitrate_kbps() const { return bitrate_kbps_; }

private:
    void push_coded_bit(float llr);
    void push_decoded_bit(uint8_t bit);
    void push_decoded_byte(uint8_t byte);
    void try_lock_bit_sync();
    void handle_tsp_block(const uint8_t blk[204]);
    void try_lock_prbs_phase(const uint8_t blk[204]);
    void descramble_and_emit(const uint8_t blk[204], int pkt_idx_in_frame);

    static uint8_t clock_prbs_byte(uint16_t &reg);

    int mod_bits_ = 2;
    int code_rate_idx_ = 1; // 2/3 default
    int time_interleaving_ = 4;
    int tsp_per_frame_ = 64;
    bool configured_ = false;

    // Time de-interleaver circular buffers (384 carriers)
    std::array<std::vector<Complex>, DATA_CARRIERS> tdi_sym_{};
    std::array<std::vector<float>, DATA_CARRIERS> tdi_csi_{};
    std::array<int, DATA_CARRIERS> tdi_pos_{};

    // Bit de-interleaver circular buffers (up to 6 bits)
    std::array<std::vector<float>, 6> bdi_buf_{};
    std::array<int, 6> bdi_pos_{};
    int bdi_delay_[6] = {0, 120, 0, 0, 0, 0};

    // Depuncturer state
    std::vector<float> depunc_pair_;
    int punc_idx_ = 0;
    int punc_phase_ = 0;
    int skip_coded_bits_ = 0;
    int sym_since_lock_attempt_ = 0;
    float vit_pair_[2] = {0.0f, 0.0f};
    int vit_pair_len_ = 0;

    // Viterbi & bit-level 0x47 sync buffer
    ViterbiK7 viterbi_;
    static constexpr int BIT_BUF_SIZE = 32768; // power-of-2; holds >20 TSPs (>2244*8=17952 bits)
    static constexpr int BIT_BUF_MASK = BIT_BUF_SIZE - 1;
    std::array<uint8_t, BIT_BUF_SIZE> bit_buf_{};
    uint32_t bit_write_ = 0;
    uint32_t bit_count_ = 0;
    uint8_t cur_byte_ = 0;
    int cur_byte_bits_ = 0;
    uint64_t decoded_byte_count_ = 0;

    // Byte de-interleaver raw ring buffer
    static constexpr int RAW_BUF_SIZE = 4096;
    std::array<uint8_t, RAW_BUF_SIZE> raw_buf_{};
    int raw_write_ = 0;
    int raw_count_ = 0;
    bool byte_synced_ = false;
    int byte_branch_phase_ = 0;
    uint64_t byte_next_read_ = 0; // index in total decoded_byte_count_ for next blk[0]
    int byte_bad_syncs_ = 0;
    std::array<uint8_t, 204> cur_blk_{};
    int cur_blk_len_ = 0;

    // PRBS / frame descrambler state
    bool prbs_locked_ = false;
    int prbs_pkt_idx_ = 0;
    uint16_t prbs_reg_ = 0x00A9;
    std::vector<std::array<uint8_t, 204>> prbs_search_buf_;
    std::vector<std::array<uint8_t, 203>> prbs_tables_; // precomputed PRBS bytes per packet in frame
    int prbs_bad_rs_ = 0;

    // RS decoder & stats
    ReedSolomon204_188 rs_;
    bool ts_locked_ = false;
    uint64_t ts_packets_ = 0;
    uint64_t rs_corrected_bytes_ = 0;
    uint64_t rs_uncorrectable_ = 0;
    float bitrate_kbps_ = 0.0f;
    uint64_t sym_count_ = 0;

    IsdbtTsCallback ts_cb_ = nullptr;
    void *ts_ud_ = nullptr;
};

class OfdmSync {
public:
    OfdmSync();
    ~OfdmSync();

    void reset();
    void configure_input(double sample_rate_hz, double if_freq_hz);
    void set_invert_iq(bool invert);

    // Feed float32 complex samples; calls on_symbol for each equalized OFDM symbol
    void feed(const Complex *samples, size_t count, const std::function<void(const OfdmSymbol &)> &on_symbol);

    bool ofdm_locked() const { return ofdm_locked_; }
    int guard_interval_denom() const { return gi_denom_; }
    float cfo_hz() const { return total_cfo_hz_; }
    float sco_ppm() const { return sco_ppm_; }
    float snr_db() const { return snr_db_; }
    float mer_db() const { return mer_db_; }
    float signal_level_dbfs() const { return signal_level_dbfs_; }

private:
    void build_lpf();
    void process_baseband(Complex sample, const std::function<void(const OfdmSymbol &)> &on_symbol);
    void run_fft(const Complex *time_buf, Complex *freq_shifted_out);
    bool acquire_gi();
    bool acquire_freq_and_mod4(const std::function<void(const OfdmSymbol &)> &on_symbol);
    void track_and_equalize(const Complex *freq_shifted, OfdmSymbol &out);

    // Input front-end
    double in_fs_ = RTL_DEFAULT_FS;
    double if_hz_ = RTL_DEFAULT_IF_HZ;
    bool invert_iq_ = false;
    bool bypass_resampler_ = false;
    double nco_phase_ = 0.0;
    double fine_cfo_hz_ = 0.0;

    // 63-tap low-pass FIR
    static constexpr int LPF_TAPS = 63;
    std::array<float, LPF_TAPS> lpf_coeffs_{};
    std::array<Complex, LPF_TAPS> lpf_hist_{};
    int lpf_pos_ = 0;

    // Cubic Hermite fractional resampler state
    double resample_ratio_ = RTL_DEFAULT_FS / ISDBT_BASE_FS; // input samples per output sample
    double resample_pos_ = 0.0;
    std::array<Complex, 4> rs_hist_{};
    double sco_ppm_ = 0.0;
    double sco_int_ = 0.0;

    // Baseband circular buffer for GI/OFDM extraction
    static constexpr int BB_BUF_SIZE = 8192;
    std::vector<Complex> bb_buf_;
    int64_t bb_total_ = 0;
    int64_t next_sym_start_ = 0; // sample index of GI start of next OFDM symbol

    // Signal level tracking
    float power_ema_ = 1e-6f;
    float signal_level_dbfs_ = -90.0f;

    // Sync state
    bool gi_locked_ = false;
    bool ofdm_locked_ = false;
    int gi_len_ = 128;   // 1/8 default
    int gi_denom_ = 8;
    int int_cfo_ = 0;    // integer carrier offset
    int sym_mod4_ = 0;
    int acq_sym_count_ = 0;
    int last_cand_shift_ = 9999;
    int last_cand_m0_ = -1;
    int acq_agree_ = 0;
    int unlock_counter_ = 0;
    float total_cfo_hz_ = 0.0f;
    float frac_cfo_ = 0.0f;
    double timing_err_int_ = 0.0;

    // Stored FFT symbols during joint int_cfo / sym_mod4 acquisition
    std::array<std::array<Complex, FFT_SIZE>, 4> acq_ffts_{};

    // Channel estimation at every 3rd carrier (144 entries covering 0, 3, ..., 429)
    static constexpr int SP_GRID = SEG0_CARRIERS / 3; // 144
    std::array<Complex, SP_GRID> h_grid_{};
    std::array<bool, SP_GRID> h_valid_{};
    int h_init_syms_ = 0;

    float snr_db_ = 0.0f;
    float mer_db_ = 0.0f;

    // Accelerate vDSP FFT setup
    void *fft_setup_ = nullptr;
    std::array<float, FFT_SIZE> fft_re_{};
    std::array<float, FFT_SIZE> fft_im_{};
};

} // namespace isdbt

#endif // DSP_INTERNAL_HPP
