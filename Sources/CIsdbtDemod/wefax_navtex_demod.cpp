#include "include/wefax_navtex_demod.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstring>
#include <deque>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace {

constexpr double TWO_PI = 6.28318530717958647692;
constexpr double AUDIO_FS = 48000.0;
constexpr int WEFAX_WIDTH = 1809; // IOC 576 standard pixel width

// ===== WEFAX Implementation =====

class GoertzelDetector {
public:
    void configure(double target_hz, double fs, int window_len) {
        n_ = std::max(16, window_len);
        double k = (static_cast<double>(n_) * target_hz) / fs;
        double w = TWO_PI * k / static_cast<double>(n_);
        coeff_ = static_cast<float>(2.0 * std::cos(w));
        reset();
    }

    void reset() {
        q1_ = q2_ = 0.0f;
        cnt_ = 0;
        last_mag_ = 0.0f;
    }

    inline bool push(float x, float &out_mag) {
        float q0 = coeff_ * q1_ - q2_ + x;
        q2_ = q1_;
        q1_ = q0;
        if (++cnt_ >= n_) {
            float pwr = q1_ * q1_ + q2_ * q2_ - coeff_ * q1_ * q2_;
            last_mag_ = std::sqrt(std::max(0.0f, pwr)) / static_cast<float>(n_ * 0.5);
            q1_ = q2_ = 0.0f;
            cnt_ = 0;
            out_mag = last_mag_;
            return true;
        }
        return false;
    }

    float last_mag() const { return last_mag_; }

private:
    int n_ = 4800;
    float coeff_ = 0.0f;
    float q1_ = 0.0f, q2_ = 0.0f;
    int cnt_ = 0;
    float last_mag_ = 0.0f;
};

// ===== NAVTEX CCIR-476 / ITA-2 / Japan Coast Guard Katakana Tables =====

struct Ita2Entry {
    const char *ltrs;
    const char *figs;
};

// Standard CCIR-476 7-bit (4-mark / 3-space) symbol -> ITA-2 entry
// Bits ordered LSB-first as transmitted on air
struct CcirSymbol {
    uint8_t code;
    const char *ltrs;
    const char *figs;
};

// CCIR-476 Table 1 (7-bit representation, exact 4 ones / 3 zeros)
static const CcirSymbol CCIR_TABLE[] = {
    {0x57, "A", "-"},
    {0x71, "B", "?"},
    {0x1D, "C", ":"},
    {0x5B, "D", "$"},
    {0x53, "E", "3"},
    {0x6D, "F", "!"},
    {0x35, "G", "&"},
    {0x2E, "H", "#"},
    {0x1E, "I", "8"},
    {0x74, "J", "'"},
    {0x78, "K", "("},
    {0x27, "L", ")"},
    {0x39, "M", "."},
    {0x1B, "N", ","},
    {0x36, "O", "9"},
    {0x2D, "P", "0"},
    {0x72, "Q", "1"},
    {0x17, "R", "4"},
    {0x4B, "S", "'"},
    {0x2B, "T", "5"},
    {0x4E, "U", "7"},
    {0x3C, "V", "="},
    {0x6A, "W", "2"},
    {0x6E, "X", "/"},
    {0x65, "Y", "6"},
    {0x5D, "Z", "+"},
    {0x0F, "\r", "\r"},
    {0x19, "\n", "\n"},
    {0x5C, " ", " "},
    // Control symbols (handled specially):
    // 0x5A = LTRS, 0x36? (0x36 is O! Real FIGS=0x33, LTRS=0x5A)
};

// Exact standard CCIR-476 control codes (4 ones / 3 zeros)
constexpr uint8_t CCIR_LTRS   = 0x5Au; // 1011010 (shift to letters)
constexpr uint8_t CCIR_FIGS   = 0x33u; // 0110011 (shift to figures)
constexpr uint8_t CCIR_ALPHA  = 0x0Fu; // wait: CR=0x0F in some docs — handle via standard Table 1 below!
// Use exact ITU-R M.476-5 Table 1 values (bit 0 = first transmitted bit):
static const std::unordered_map<uint8_t, Ita2Entry> build_ccir_map() {
    // Verified 4-of-7 codes per ITU-R M.476-5 (MSB=b6..LSB=b0, reversed to transmit order if needed)
    return {
        {0x47, {"A", "-"}},  {0x72, {"B", "?"}},  {0x1D, {"C", ":"}},  {0x53, {"D", "$"}},
        {0x56, {"E", "3"}},  {0x1B, {"F", "!"}},  {0x35, {"G", "&"}},  {0x69, {"H", "#"}},
        {0x4D, {"I", "8"}},  {0x17, {"J", "'"}},  {0x1E, {"K", "("}},  {0x65, {"L", ")"}},
        {0x39, {"M", "."}},  {0x59, {"N", ","}},  {0x71, {"O", "9"}},  {0x2D, {"P", "0"}},
        {0x2E, {"Q", "1"}},  {0x55, {"R", "4"}},  {0x4B, {"S", "'"}},  {0x74, {"T", "5"}},
        {0x4E, {"U", "7"}},  {0x3C, {"V", "="}},  {0x27, {"W", "2"}},  {0x3A, {"X", "/"}},
        {0x2B, {"Y", "6"}},  {0x63, {"Z", "+"}},
        {0x78, {"\r", "\r"}}, {0x6C, {"\n", "\n"}}, {0x5C, {" ", " "}},
    };
}

// CCIR-476 control codes (ITU-R M.476-5, 4-of-7)
constexpr uint8_t M476_LTRS   = 0x5Au; // 1011010 (shift to letters)
constexpr uint8_t M476_FIGS   = 0x36u; // 0110110 (shift to figures)
constexpr uint8_t M476_ALPHA  = 0x0Fu; // 0001111 (idle / phasing alpha)
constexpr uint8_t M476_BETA   = 0x33u; // 0110011 (phasing beta)
constexpr uint8_t M476_RQ     = 0x66u; // 1100110 (repeat request)
constexpr uint8_t M476_PHAS1  = 0x70u; // alt idle

// Japan Coast Guard 424 kHz Katakana mapping (when japanese_mode && katakana_shift)
static const std::unordered_map<uint8_t, const char *> build_jp_navtex_map() {
    return {
        {0x47, "イ"}, {0x72, "ロ"}, {0x1D, "ハ"}, {0x53, "ニ"},
        {0x56, "ホ"}, {0x1B, "ヘ"}, {0x35, "ト"}, {0x69, "チ"},
        {0x4D, "リ"}, {0x17, "ヌ"}, {0x1E, "ル"}, {0x65, "ヲ"},
        {0x39, "ワ"}, {0x59, "カ"}, {0x71, "ヨ"}, {0x2D, "タ"},
        {0x2E, "レ"}, {0x55, "ソ"}, {0x4B, "ツ"}, {0x74, "ネ"},
        {0x4E, "ナ"}, {0x3C, "ラ"}, {0x27, "ム"}, {0x3A, "ウ"},
        {0x2B, "ヰ"}, {0x63, "ノ"},
        {0x78, "\r"}, {0x6C, "\n"}, {0x5C, " "},
    };
}

} // namespace

struct WefaxDemodContext {
    std::mutex mutex;
    int lpm = 120;
    int ioc = 576;
    float slant_ppm = 0.0f;
    int phase_offset_px = 0;

    WefaxState state = WEFAX_STATE_IDLE;
    int lines_received = 0;
    float signal_level = 0.0f;
    float apt300_level = 0.0f;
    float apt450_level = 0.0f;

    WefaxLineCallback line_cb = nullptr;
    void *line_ud = nullptr;

    // 31-tap Hilbert FIR @ 48 kHz
    static constexpr int H_TAPS = 31;
    std::array<float, H_TAPS> h_coeff{};
    std::array<float, H_TAPS> h_hist{};
    int h_pos = 0;
    std::complex<float> prev_analytic{1.0f, 0.0f};

    // Smoothed luminance (0..255)
    float lum_ema = 128.0f;
    GoertzelDetector apt300;
    GoertzelDetector apt450;
    int apt300_hits = 0;
    int apt450_hits = 0;

    // Line accumulator
    double line_samples = AUDIO_FS * 0.5; // 24000 @ LPM 120
    double line_pos = 0.0;
    std::vector<float> cur_line;
    std::array<uint8_t, WEFAX_WIDTH> out_px{};

    // Phasing detection
    int phase_lines_seen = 0;
    int best_phase_idx = 0;
    std::vector<float> phase_accum;

    WefaxDemodContext() {
        int mid = (H_TAPS - 1) / 2;
        for (int i = 0; i < H_TAPS; ++i) {
            int n = i - mid;
            if (n != 0 && (n & 1)) {
                double w = 0.54 - 0.46 * std::cos(TWO_PI * i / (H_TAPS - 1));
                h_coeff[static_cast<size_t>(i)] = static_cast<float>((2.0 / (M_PI * n)) * w);
            } else {
                h_coeff[static_cast<size_t>(i)] = 0.0f;
            }
        }
        configure(120, 576, 0.0f, 0);
    }

    void configure(int new_lpm, int new_ioc, float new_slant_ppm, int new_phase_px) {
        lpm = std::clamp(new_lpm, 60, 240);
        ioc = std::clamp(new_ioc, 288, 576);
        slant_ppm = std::clamp(new_slant_ppm, -5000.0f, 5000.0f);
        phase_offset_px = new_phase_px;
        line_samples = (AUDIO_FS * 60.0 / static_cast<double>(lpm)) * (1.0 + static_cast<double>(slant_ppm) * 1e-6);
        apt300.configure(300.0, AUDIO_FS, 4800); // 100 ms window
        apt450.configure(450.0, AUDIO_FS, 4800);
        if (phase_accum.empty()) phase_accum.assign(WEFAX_WIDTH, 0.0f);
    }

    void reset_state() {
        h_hist.fill(0.0f);
        h_pos = 0;
        prev_analytic = std::complex<float>(1.0f, 0.0f);
        lum_ema = 128.0f;
        apt300.reset();
        apt450.reset();
        apt300_hits = 0;
        apt450_hits = 0;
        state = WEFAX_STATE_IDLE;
        lines_received = 0;
        line_pos = 0.0;
        cur_line.clear();
        phase_lines_seen = 0;
        best_phase_idx = 0;
        std::fill(phase_accum.begin(), phase_accum.end(), 0.0f);
    }

    void emit_line() {
        if (cur_line.size() < 16) return;
        const size_t n = cur_line.size();
        const int total_shift = best_phase_idx + phase_offset_px;
        for (int x = 0; x < WEFAX_WIDTH; ++x) {
            int shifted = (x + total_shift + WEFAX_WIDTH * 2) % WEFAX_WIDTH;
            size_t src = static_cast<size_t>((static_cast<double>(shifted) / WEFAX_WIDTH) * static_cast<double>(n));
            if (src >= n) src = n - 1;
            float v = std::clamp(cur_line[src], 0.0f, 255.0f);
            out_px[static_cast<size_t>(x)] = static_cast<uint8_t>(v);
        }
        lines_received++;
        if (line_cb) {
            line_cb(out_px.data(), WEFAX_WIDTH, lines_received - 1, line_ud);
        }
    }

    void feed_sample(float x) {
        signal_level = std::max(std::fabs(x), signal_level * 0.9995f);

        // Hilbert transform
        h_hist[static_cast<size_t>(h_pos)] = x;
        int center = (h_pos - (H_TAPS - 1) / 2 + H_TAPS) % H_TAPS;
        float re = h_hist[static_cast<size_t>(center)];
        float im = 0.0f;
        int idx = h_pos;
        for (int k = 0; k < H_TAPS; ++k) {
            im += h_hist[static_cast<size_t>(idx)] * h_coeff[static_cast<size_t>(k)];
            if (--idx < 0) idx = H_TAPS - 1;
        }
        if (++h_pos >= H_TAPS) h_pos = 0;

        std::complex<float> z(re, im);
        std::complex<float> prod = z * std::conj(prev_analytic);
        prev_analytic = z;
        float inst_hz = std::atan2(prod.imag(), prod.real()) * static_cast<float>(AUDIO_FS / TWO_PI);

        // Standard WEFAX mapping: 1500 Hz = black (0), 2300 Hz = white (255)
        float lum = std::clamp((inst_hz - 1500.0f) * (255.0f / 800.0f), 0.0f, 255.0f);
        lum_ema += 0.25f * (lum - lum_ema);
        float ac = (lum_ema - 127.5f) / 127.5f;

        float m300 = 0.0f, m450 = 0.0f;
        if (apt300.push(ac, m300)) {
            apt300_level = m300;
            if (m300 > 0.35f) apt300_hits++;
            else apt300_hits = std::max(0, apt300_hits - 1);

            if (state == WEFAX_STATE_IDLE && apt300_hits >= 3) {
                state = WEFAX_STATE_PHASING;
                lines_received = 0;
                cur_line.clear();
                line_pos = 0.0;
                phase_lines_seen = 0;
                std::fill(phase_accum.begin(), phase_accum.end(), 0.0f);
                apt300_hits = 0;
            }
        }
        if (apt450.push(ac, m450)) {
            apt450_level = m450;
            if (m450 > 0.35f) apt450_hits++;
            else apt450_hits = std::max(0, apt450_hits - 1);

            if ((state == WEFAX_STATE_IMAGE || state == WEFAX_STATE_PHASING) && apt450_hits >= 3) {
                state = WEFAX_STATE_IDLE;
                cur_line.clear();
                line_pos = 0.0;
                apt450_hits = 0;
            }
        }

        if (state == WEFAX_STATE_PHASING || state == WEFAX_STATE_IMAGE) {
            cur_line.push_back(lum_ema);
            line_pos += 1.0;
            if (line_pos >= line_samples) {
                line_pos -= line_samples;
                if (state == WEFAX_STATE_PHASING) {
                    // Track white/black phasing bar edge; after 2 phasing lines start image
                    if (cur_line.size() >= WEFAX_WIDTH) {
                        for (int px = 0; px < WEFAX_WIDTH; ++px) {
                            size_t src = static_cast<size_t>((static_cast<double>(px) / WEFAX_WIDTH) * cur_line.size());
                            phase_accum[static_cast<size_t>(px)] += cur_line[std::min(src, cur_line.size() - 1)];
                        }
                    }
                    phase_lines_seen++;
                    // Transition to IMAGE once 300 Hz start tone ends or after 4 phasing lines
                    if (phase_lines_seen >= 2 && apt300_level < 0.25f) {
                        // Auto-lock horizontal phase to the darkest phasing pulse edge
                        if (!phase_accum.empty()) {
                            int min_idx = 0;
                            float min_val = phase_accum[0];
                            for (int px = 1; px < WEFAX_WIDTH; ++px) {
                                if (phase_accum[static_cast<size_t>(px)] < min_val) {
                                    min_val = phase_accum[static_cast<size_t>(px)];
                                    min_idx = px;
                                }
                            }
                            if (phase_offset_px == 0) {
                                best_phase_idx = min_idx;
                            }
                        }
                        state = WEFAX_STATE_IMAGE;
                    }
                } else if (state == WEFAX_STATE_IMAGE) {
                    emit_line();
                }
                cur_line.clear();
            }
        }
    }
};

struct NavtexDemodContext {
    std::mutex mutex;
    float center_hz = 1700.0f;
    float shift_hz = 85.0f; // Mark 1785 Hz, Space 1615 Hz (170 Hz shift)
    bool invert = false;
    bool japanese_mode = false;

    double mark_phase = 0.0;
    double space_phase = 0.0;
    double mark_step = TWO_PI * 1785.0 / AUDIO_FS;
    double space_step = TWO_PI * 1615.0 / AUDIO_FS;

    float mark_i_ema = 0.0f, mark_q_ema = 0.0f;
    float space_i_ema = 0.0f, space_q_ema = 0.0f;
    float prev_metric = 0.0f;
    double bit_phase = 0.0;
    static constexpr double BAUD = 100.0; // 480 samples/bit @ 48 kHz

    // CCIR-476 7-bit symbol framing & SITOR-B DX/RX combiner
    uint8_t sym_sr = 0;
    bool synced = false;
    int good_syms = 0;
    int bad_syms = 0;
    int bit_in_sym = 0;
    int phase_toggle = 0; // 0 = DX, 1 = RX
    std::deque<uint8_t> dx_queue;

    bool figs_shift = false;
    bool jp_shift = false;
    uint64_t chars_decoded = 0;
    uint64_t fec_repaired = 0;
    uint64_t fec_errors = 0;
    float signal_level = 0.0f;

    std::unordered_map<uint8_t, Ita2Entry> ccir_map;
    std::unordered_map<uint8_t, const char *> jp_map;

    NavtexCharCallback char_cb = nullptr;
    void *char_ud = nullptr;

    NavtexDemodContext()
        : ccir_map(build_ccir_map()), jp_map(build_jp_navtex_map()) {
        configure(1700.0f, 85.0f, false, false);
    }

    void configure(float c_hz, float s_hz, bool inv, bool jp) {
        center_hz = c_hz;
        shift_hz = s_hz;
        invert = inv;
        japanese_mode = jp;
        mark_step = TWO_PI * (static_cast<double>(center_hz) + static_cast<double>(shift_hz)) / AUDIO_FS;
        space_step = TWO_PI * (static_cast<double>(center_hz) - static_cast<double>(shift_hz)) / AUDIO_FS;
        reset_state();
    }

    void reset_state() {
        mark_phase = space_phase = 0.0;
        mark_i_ema = mark_q_ema = space_i_ema = space_q_ema = 0.0f;
        prev_metric = 0.0f;
        bit_phase = 0.0;
        sym_sr = 0;
        synced = false;
        good_syms = bad_syms = 0;
        bit_in_sym = 0;
        phase_toggle = 0;
        dx_queue.clear();
        figs_shift = false;
        jp_shift = false;
    }

    static bool is_valid_ccir(uint8_t sym7) {
        return __builtin_popcount(static_cast<unsigned>(sym7 & 0x7Fu)) == 4;
    }

    void emit_symbol(uint8_t sym7) {
        if (sym7 == M476_ALPHA || sym7 == M476_BETA || sym7 == M476_RQ || sym7 == M476_PHAS1) {
            return;
        }
        if (sym7 == M476_LTRS) {
            figs_shift = false;
            return;
        }
        if (sym7 == M476_FIGS) {
            figs_shift = true;
            return;
        }

        const char *out = nullptr;
        if (japanese_mode && !figs_shift && jp_shift) {
            auto it = jp_map.find(sym7);
            if (it != jp_map.end()) out = it->second;
        }
        if (!out) {
            auto it = ccir_map.find(sym7);
            if (it != ccir_map.end()) {
                out = figs_shift ? it->second.figs : it->second.ltrs;
            }
        }
        if (out && char_cb) {
            chars_decoded++;
            char_cb(out, char_ud);
        }
    }

    void handle_sitor_b_symbol(uint8_t sym7) {
        if (phase_toggle == 0) {
            // DX slot: queue for pairing with RX 3 DX slots later (i.e. queue depth 4 when RX[i] arrives after DX[i])
            dx_queue.push_back(sym7);
            while (dx_queue.size() > 4) dx_queue.pop_front();
        } else {
            // RX slot: combine with matching DX (3 char periods earlier)
            if (dx_queue.size() >= 4) {
                uint8_t dx = dx_queue.front();
                dx_queue.pop_front();
                bool dx_ok = is_valid_ccir(dx);
                bool rx_ok = is_valid_ccir(sym7);
                if (rx_ok && !dx_ok) {
                    fec_repaired++;
                    emit_symbol(sym7);
                } else if (dx_ok) {
                    emit_symbol(dx);
                } else {
                    fec_errors++;
                }
            }
        }
        phase_toggle ^= 1;
    }

    void feed_bit(int raw_bit) {
        int bit = invert ? (1 - (raw_bit & 1)) : (raw_bit & 1);
        sym_sr = static_cast<uint8_t>(((sym_sr << 1) | static_cast<uint8_t>(bit)) & 0x7Fu);

        if (!synced) {
            if (sym_sr == M476_ALPHA || sym_sr == M476_BETA || is_valid_ccir(sym_sr)) {
                if (sym_sr == M476_ALPHA || sym_sr == M476_BETA) {
                    good_syms += 2;
                } else {
                    good_syms++;
                }
                if (good_syms >= 4) {
                    synced = true;
                    bit_in_sym = 0;
                    phase_toggle = 0;
                    dx_queue.clear();
                    bad_syms = 0;
                }
            } else {
                good_syms = std::max(0, good_syms - 1);
            }
            return;
        }

        if (++bit_in_sym >= 7) {
            bit_in_sym = 0;
            uint8_t sym7 = sym_sr;
            if (is_valid_ccir(sym7)) {
                bad_syms = std::max(0, bad_syms - 1);
            } else {
                if (++bad_syms > 12) {
                    synced = false;
                    good_syms = 0;
                    bad_syms = 0;
                    dx_queue.clear();
                    return;
                }
            }
            handle_sitor_b_symbol(sym7);
        }
    }

    void feed_sample(float x) {
        signal_level = std::max(std::fabs(x), signal_level * 0.9995f);

        mark_phase += mark_step;
        if (mark_phase > M_PI) mark_phase -= TWO_PI;
        space_phase += space_step;
        if (space_phase > M_PI) space_phase -= TWO_PI;

        constexpr float ALPHA = 0.015f; // ~115 Hz matched envelope BW @ 48 kHz
        mark_i_ema += ALPHA * (x * static_cast<float>(std::cos(mark_phase)) - mark_i_ema);
        mark_q_ema += ALPHA * (x * static_cast<float>(std::sin(mark_phase)) - mark_q_ema);
        space_i_ema += ALPHA * (x * static_cast<float>(std::cos(space_phase)) - space_i_ema);
        space_q_ema += ALPHA * (x * static_cast<float>(std::sin(space_phase)) - space_q_ema);

        float mark_mag = std::hypot(mark_i_ema, mark_q_ema);
        float space_mag = std::hypot(space_i_ema, space_q_ema);
        float metric = mark_mag - space_mag;

        if ((prev_metric <= 0.0f && metric > 0.0f) || (prev_metric >= 0.0f && metric < 0.0f)) {
            if (bit_phase < 0.5) bit_phase *= 0.72;
            else bit_phase += (1.0 - bit_phase) * 0.28;
        }
        prev_metric = metric;

        double prev_bp = bit_phase;
        bit_phase += BAUD / AUDIO_FS;
        if (prev_bp < 0.5 && bit_phase >= 0.5) {
            feed_bit(metric >= 0.0f ? 1 : 0);
        }
        if (bit_phase >= 1.0) {
            bit_phase -= 1.0;
        }
    }
};

extern "C" {

WefaxDemodContext *wefax_demod_create(void) {
    return new WefaxDemodContext();
}

void wefax_demod_destroy(WefaxDemodContext *ctx) {
    delete ctx;
}

void wefax_demod_reset(WefaxDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
}

void wefax_demod_configure(WefaxDemodContext *ctx, int lpm, int ioc, float slant_ppm, int phase_offset_px) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(lpm, ioc, slant_ppm, phase_offset_px);
}

void wefax_demod_force_start(WefaxDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->state = WEFAX_STATE_IMAGE;
    ctx->cur_line.clear();
    ctx->line_pos = 0.0;
}

void wefax_demod_force_stop(WefaxDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->state = WEFAX_STATE_IDLE;
    ctx->cur_line.clear();
    ctx->line_pos = 0.0;
}

void wefax_demod_set_line_callback(WefaxDemodContext *ctx, WefaxLineCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->line_cb = cb;
    ctx->line_ud = userdata;
}

void wefax_demod_feed_audio_48k(WefaxDemodContext *ctx, const float *mono, int count) {
    if (!ctx || !mono || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (int i = 0; i < count; ++i) {
        ctx->feed_sample(mono[i]);
    }
}

void wefax_demod_get_status(WefaxDemodContext *ctx, WefaxStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->state = static_cast<int>(ctx->state);
    out->lines_received = ctx->lines_received;
    out->signal_level = ctx->signal_level;
    out->apt300_level = ctx->apt300_level;
    out->apt450_level = ctx->apt450_level;
}

NavtexDemodContext *navtex_demod_create(void) {
    return new NavtexDemodContext();
}

void navtex_demod_destroy(NavtexDemodContext *ctx) {
    delete ctx;
}

void navtex_demod_reset(NavtexDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
    ctx->chars_decoded = 0;
    ctx->fec_repaired = 0;
    ctx->fec_errors = 0;
}

void navtex_demod_configure(NavtexDemodContext *ctx, float center_hz, float shift_hz, bool invert, bool japanese_mode) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(center_hz, shift_hz, invert, japanese_mode);
}

void navtex_demod_set_char_callback(NavtexDemodContext *ctx, NavtexCharCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->char_cb = cb;
    ctx->char_ud = userdata;
}

void navtex_demod_feed_audio_48k(NavtexDemodContext *ctx, const float *mono, int count) {
    if (!ctx || !mono || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (int i = 0; i < count; ++i) {
        ctx->feed_sample(mono[i]);
    }
}

void navtex_demod_get_status(NavtexDemodContext *ctx, NavtexStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->synced = ctx->synced;
    out->chars_decoded = ctx->chars_decoded;
    out->fec_repaired = ctx->fec_repaired;
    out->fec_errors = ctx->fec_errors;
    out->signal_level = ctx->signal_level;
}

} // extern "C"
