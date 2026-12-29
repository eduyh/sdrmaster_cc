#include "dsp_internal.hpp"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace isdbt {

namespace {
constexpr double TWO_PI = 6.28318530717958647692;
constexpr float TWO_PI_F = 6.28318530717958647692f;
} // namespace

OfdmSync::OfdmSync() : bb_buf_(BB_BUF_SIZE, Complex(0.0f, 0.0f)) {
    fft_setup_ = vDSP_create_fftsetup(10, kFFTRadix2); // 2^10 = 1024
    build_lpf();
    reset();
}

OfdmSync::~OfdmSync() {
    if (fft_setup_) {
        vDSP_destroy_fftsetup(static_cast<FFTSetup>(fft_setup_));
        fft_setup_ = nullptr;
    }
}

void OfdmSync::configure_input(double sample_rate_hz, double if_freq_hz) {
    in_fs_ = sample_rate_hz;
    if_hz_ = if_freq_hz;
    bypass_resampler_ = (std::fabs(in_fs_ - ISDBT_BASE_FS) < 1.0 && std::fabs(if_hz_) < 1.0);
    resample_ratio_ = in_fs_ / ISDBT_BASE_FS;
    build_lpf();
    reset();
}

void OfdmSync::set_invert_iq(bool invert) {
    invert_iq_ = invert;
}

void OfdmSync::build_lpf() {
    // Blackman-windowed sinc low-pass filter passing +/- 235 kHz (1seg bandwidth is +/- 214.5 kHz)
    double cutoff = 235000.0 / in_fs_;
    if (cutoff > 0.45) cutoff = 0.45;
    int mid = (LPF_TAPS - 1) / 2;
    double sum = 0.0;
    for (int i = 0; i < LPF_TAPS; ++i) {
        double n = static_cast<double>(i - mid);
        double sinc = (n == 0.0) ? (2.0 * cutoff) : (std::sin(TWO_PI * cutoff * n) / (M_PI * n));
        double w = 0.42 - 0.5 * std::cos(TWO_PI * i / (LPF_TAPS - 1))
                        + 0.08 * std::cos(2.0 * TWO_PI * i / (LPF_TAPS - 1));
        lpf_coeffs_[i] = static_cast<float>(sinc * w);
        sum += lpf_coeffs_[i];
    }
    if (sum > 0.0) {
        for (int i = 0; i < LPF_TAPS; ++i) {
            lpf_coeffs_[i] = static_cast<float>(lpf_coeffs_[i] / sum);
        }
    }
}

void OfdmSync::reset() {
    nco_phase_ = 0.0;
    fine_cfo_hz_ = 0.0;
    lpf_hist_.fill(Complex(0.0f, 0.0f));
    lpf_pos_ = 0;
    rs_hist_.fill(Complex(0.0f, 0.0f));
    resample_pos_ = 0.0;
    sco_ppm_ = 0.0;
    sco_int_ = 0.0;
    std::fill(bb_buf_.begin(), bb_buf_.end(), Complex(0.0f, 0.0f));
    bb_total_ = 0;
    next_sym_start_ = 0;
    power_ema_ = 1e-6f;
    signal_level_dbfs_ = -90.0f;

    gi_locked_ = false;
    ofdm_locked_ = false;
    gi_len_ = 128;
    gi_denom_ = 8;
    int_cfo_ = 0;
    sym_mod4_ = 0;
    acq_sym_count_ = 0;
    last_cand_shift_ = 9999;
    last_cand_m0_ = -1;
    acq_agree_ = 0;
    unlock_counter_ = 0;
    total_cfo_hz_ = 0.0f;
    frac_cfo_ = 0.0f;
    timing_err_int_ = 0.0;

    h_grid_.fill(Complex(1.0f, 0.0f));
    h_valid_.fill(false);
    h_init_syms_ = 0;
    snr_db_ = 0.0f;
    mer_db_ = 0.0f;
}

void OfdmSync::run_fft(const Complex *time_buf, Complex *freq_shifted_out) {
    for (int i = 0; i < FFT_SIZE; ++i) {
        fft_re_[i] = time_buf[i].real();
        fft_im_[i] = time_buf[i].imag();
    }
    DSPSplitComplex split{fft_re_.data(), fft_im_.data()};
    vDSP_fft_zip(static_cast<FFTSetup>(fft_setup_), &split, 1, 10, FFT_FORWARD);

    // fftshift so DC (bin 0) moves to index 512
    constexpr int HALF = FFT_SIZE / 2;
    for (int i = 0; i < HALF; ++i) {
        freq_shifted_out[i] = Complex(fft_re_[i + HALF], fft_im_[i + HALF]);
        freq_shifted_out[i + HALF] = Complex(fft_re_[i], fft_im_[i]);
    }
}

void OfdmSync::feed(const Complex *samples, size_t count, const std::function<void(const OfdmSymbol &)> &on_symbol) {
    if (!samples || count == 0) return;

    const double base_mix_hz = -if_hz_;
    const double base_step = TWO_PI / in_fs_;

    for (size_t i = 0; i < count; ++i) {
        Complex s = samples[i];
        if (invert_iq_) s = Complex(s.real(), -s.imag());

        float p = std::norm(s);
        power_ema_ += 0.002f * (p - power_ema_);
        if ((i & 255) == 0) {
            signal_level_dbfs_ = 10.0f * std::log10(std::max(power_ema_, 1e-10f));
        }

        if (bypass_resampler_) {
            // Apply fine CFO correction directly
            double step = (base_mix_hz - fine_cfo_hz_) * base_step;
            nco_phase_ += step;
            if (nco_phase_ > M_PI) nco_phase_ -= TWO_PI;
            else if (nco_phase_ < -M_PI) nco_phase_ += TWO_PI;
            Complex rot(static_cast<float>(std::cos(nco_phase_)), static_cast<float>(std::sin(nco_phase_)));
            process_baseband(s * rot, on_symbol);
            continue;
        }

        // Frequency shift (-IF - fine CFO)
        double total_shift = base_mix_hz - fine_cfo_hz_;
        nco_phase_ += total_shift * base_step;
        if (nco_phase_ > M_PI) nco_phase_ -= TWO_PI;
        else if (nco_phase_ < -M_PI) nco_phase_ += TWO_PI;
        Complex mixed = s * Complex(static_cast<float>(std::cos(nco_phase_)), static_cast<float>(std::sin(nco_phase_)));

        // 63-tap LPF
        lpf_hist_[lpf_pos_] = mixed;
        Complex acc(0.0f, 0.0f);
        int idx = lpf_pos_;
        for (int k = 0; k < LPF_TAPS; ++k) {
            acc += lpf_hist_[idx] * lpf_coeffs_[k];
            if (--idx < 0) idx = LPF_TAPS - 1;
        }
        lpf_pos_ = (lpf_pos_ + 1) % LPF_TAPS;

        // Shift into cubic Hermite interpolator buffer
        rs_hist_[0] = rs_hist_[1];
        rs_hist_[1] = rs_hist_[2];
        rs_hist_[2] = rs_hist_[3];
        rs_hist_[3] = acc;

        // Dynamic ratio incorporates SCO tracking: when TX runs faster (+sco_ppm), each TX symbol spans fewer input samples
        double dyn_ratio = resample_ratio_ * (1.0 - sco_ppm_ * 1e-6);
        while (resample_pos_ < 1.0) {
            float mu = static_cast<float>(resample_pos_);
            // 4-point cubic Hermite interpolation around rs_hist_[1]..rs_hist_[2]
            Complex y0 = rs_hist_[0], y1 = rs_hist_[1], y2 = rs_hist_[2], y3 = rs_hist_[3];
            Complex c0 = y1;
            Complex c1 = 0.5f * (y2 - y0);
            Complex c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
            Complex c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
            Complex out_s = ((c3 * mu + c2) * mu + c1) * mu + c0;
            process_baseband(out_s, on_symbol);
            resample_pos_ += dyn_ratio;
        }
        resample_pos_ -= 1.0;
    }
}

void OfdmSync::process_baseband(Complex sample, const std::function<void(const OfdmSymbol &)> &on_symbol) {
    bb_buf_[bb_total_ % BB_BUF_SIZE] = sample;
    bb_total_++;

    if (!gi_locked_) {
        // Wait until we have ~4 max symbols buffered before running GI acquisition
        if (bb_total_ >= 5200 && (bb_total_ % 1024) == 0) {
            acquire_gi();
        }
        return;
    }

    int sym_len = FFT_SIZE + gi_len_;
    if (bb_total_ < next_sym_start_ + sym_len) {
        return;
    }
    // Keep safety margin if next_sym_start_ fell too far behind
    if (bb_total_ - next_sym_start_ > BB_BUF_SIZE - 256) {
        next_sym_start_ = bb_total_ - sym_len;
    }

    // Refine symbol timing using cyclic prefix correlation around next_sym_start_
    int win_back = std::min(16, gi_len_ / 4);
    double best_score = -1.0;
    int best_off = 0;
    Complex best_corr(0.0f, 0.0f);
    for (int off = -win_back; off <= win_back; ++off) {
        int64_t start = next_sym_start_ + off;
        if (bb_total_ - start > BB_BUF_SIZE - 32 || start + sym_len > bb_total_) continue;
        Complex c(0.0f, 0.0f);
        float e1 = 0.0f, e2 = 0.0f;
        for (int k = 0; k < gi_len_; ++k) {
            Complex a = bb_buf_[(start + k) % BB_BUF_SIZE];
            Complex b = bb_buf_[(start + k + FFT_SIZE) % BB_BUF_SIZE];
            c += a * std::conj(b);
            e1 += std::norm(a);
            e2 += std::norm(b);
        }
        float norm_den = std::sqrt(e1 * e2) + 1e-12f;
        double score = std::abs(c) / norm_den;
        if (score > best_score) {
            best_score = score;
            best_off = off;
            best_corr = c;
        }
    }

    if (best_score < 0.12 && !ofdm_locked_) {
        unlock_counter_++;
        if (unlock_counter_ > 12) {
            gi_locked_ = false;
            ofdm_locked_ = false;
            unlock_counter_ = 0;
            return;
        }
    } else if (!ofdm_locked_ && best_score > 0.25) {
        unlock_counter_ = 0;
    }

    // Smoothly track symbol timing (don't jump abruptly when locked)
    if (!ofdm_locked_) {
        next_sym_start_ += best_off / 2;
    }

    // Fractional CFO estimate from CP phase:
    // If signal has frequency offset +df, then s[t + N] = s[t] * exp(+j * 2pi * df * N / fs)
    // so s[t] * conj(s[t+N]) has phase -2pi * df / carrier_spacing!
    if (best_score > 0.18) {
        float cp_angle = std::arg(best_corr);
        float est_frac = -cp_angle / TWO_PI_F; // in carrier spacings (-0.5 .. +0.5)
        frac_cfo_ = est_frac;
        double carrier_hz = ISDBT_BASE_FS / FFT_SIZE; // ~992.063 Hz
        if (!ofdm_locked_) {
            fine_cfo_hz_ += 0.35 * (est_frac * carrier_hz);
        } else {
            // Smaller gain when pilot CPE loop is active
            fine_cfo_hz_ += 0.05 * (est_frac * carrier_hz);
        }
        // Keep residual CFO reasonable
        if (std::fabs(fine_cfo_hz_) > 150000.0) fine_cfo_hz_ = 0.0;
    }

    // Extract FFT window positioned slightly inside GI to tolerate minor timing jitter/multipath
    int fft_offset = std::max(0, gi_len_ - std::min(16, gi_len_ / 8));
    std::array<Complex, FFT_SIZE> time_win{};
    int64_t fft_start = next_sym_start_ + fft_offset;
    for (int k = 0; k < FFT_SIZE; ++k) {
        time_win[k] = bb_buf_[(fft_start + k) % BB_BUF_SIZE];
    }

    // Advance to next symbol
    next_sym_start_ += sym_len;

    if (!ofdm_locked_) {
        std::array<Complex, FFT_SIZE> spec{};
        run_fft(time_win.data(), spec.data());
        acq_ffts_[acq_sym_count_ % 4] = spec;
        acq_sym_count_++;
        if (acq_sym_count_ >= 4) {
            acquire_freq_and_mod4(on_symbol);
        }
        return;
    }

    // Run FFT and equalize
    std::array<Complex, FFT_SIZE> spec{};
    run_fft(time_win.data(), spec.data());
    OfdmSymbol sym{};
    track_and_equalize(spec.data(), sym);
    total_cfo_hz_ = static_cast<float>(fine_cfo_hz_ + int_cfo_ * (ISDBT_BASE_FS / FFT_SIZE));
    sym_mod4_ = (sym_mod4_ + 1) & 3;
    on_symbol(sym);
}

bool OfdmSync::acquire_gi() {
    // Test GI candidates LONGEST-FIRST: 1/4 (256), 1/8 (128), 1/16 (64), 1/32 (32).
    // A shorter GI window fits inside a longer GI cyclic prefix and produces an equally high
    // correlation, so picking the longest candidate that matches strongly guarantees the true GI!
    constexpr int GI_CANDS[4] = {256, 128, 64, 32};
    constexpr int GI_DENOMS[4] = {4, 8, 16, 32};

    double metrics[4] = {0, 0, 0, 0};
    int64_t peak_positions[4] = {0, 0, 0, 0};
    Complex peak_corrs[4] = {};
    double max_all = 0.0;

    for (int c = 0; c < 4; ++c) {
        int gi = GI_CANDS[c];
        int sym_len = FFT_SIZE + gi;
        int64_t scan_end = bb_total_ - sym_len;
        int64_t scan_begin = std::max(bb_total_ - BB_BUF_SIZE + 2 * sym_len + 64, scan_end - sym_len);
        if (scan_begin >= scan_end) continue;

        double max_metric = -1.0;
        int64_t peak_pos = scan_begin;
        Complex peak_corr(0.0f, 0.0f);

        for (int64_t pos = scan_begin; pos < scan_end; pos += 4) {
            Complex corr(0.0f, 0.0f);
            float e1 = 0.0f, e2 = 0.0f;
            for (int sym_k = 0; sym_k < 3; ++sym_k) {
                int64_t base = pos - sym_k * sym_len;
                for (int k = 0; k < gi; k += 2) {
                    Complex a = bb_buf_[(base + k) % BB_BUF_SIZE];
                    Complex b = bb_buf_[(base + k + FFT_SIZE) % BB_BUF_SIZE];
                    corr += a * std::conj(b);
                    e1 += std::norm(a);
                    e2 += std::norm(b);
                }
            }
            double m = std::abs(corr) / (std::sqrt(e1 * e2) + 1e-12f);
            if (m > max_metric) {
                max_metric = m;
                peak_pos = pos;
                peak_corr = corr;
            }
        }

        metrics[c] = max_metric;
        peak_positions[c] = peak_pos;
        peak_corrs[c] = peak_corr;
        if (max_metric > max_all) max_all = max_metric;
    }

    if (max_all < 0.28) {
        return false;
    }

    // Choose the LONGEST GI whose correlation is at least 82% of the global maximum (and above min threshold)
    int chosen = -1;
    for (int c = 0; c < 4; ++c) {
        double min_req = (GI_CANDS[c] == 32) ? 0.42 : 0.28;
        if (metrics[c] >= min_req && metrics[c] >= 0.82 * max_all) {
            chosen = c;
            break;
        }
    }
    if (chosen < 0) {
        return false;
    }

    int best_gi = GI_CANDS[chosen];
    int best_denom = GI_DENOMS[chosen];
    int64_t best_start = peak_positions[chosen];
    Complex best_corr = peak_corrs[chosen];

    gi_len_ = best_gi;
    gi_denom_ = best_denom;
    gi_locked_ = true;

    // Advance best_start forward by whole symbols so it points near bb_total_
    int sym_len = FFT_SIZE + gi_len_;
    while (best_start + sym_len <= bb_total_) {
        best_start += sym_len;
    }
    next_sym_start_ = best_start;

    // Initial fractional CFO pull-in
    double carrier_hz = ISDBT_BASE_FS / FFT_SIZE;
    float est_frac = -std::arg(best_corr) / TWO_PI_F;
    fine_cfo_hz_ += 0.8 * (est_frac * carrier_hz);
    acq_sym_count_ = 0;
    acq_agree_ = 0;
    last_cand_shift_ = 9999;
    last_cand_m0_ = -1;
    return true;
}

bool OfdmSync::acquire_freq_and_mod4(const std::function<void(const OfdmSymbol &)> &on_symbol) {
    (void)on_symbol;
    const auto &tbl = AribTables::instance();

    // Joint search over integer CFO in [-64, +64] and starting sym_mod4 in [0, 3]
    // using differential correlation between adjacent SP carriers (invariant to channel delay!)
    float best_score = -1.0f;
    float second_score = -1.0f;
    int best_shift = 0;
    int best_m0 = 0;

    // Order of the last 4 FFTs stored in circular acq_ffts_
    int base_idx = acq_sym_count_ % 4; // oldest of the 4

    for (int shift = -64; shift <= 64; ++shift) {
        for (int m0 = 0; m0 < 4; ++m0) {
            float total = 0.0f;
            for (int s = 0; s < 4; ++s) {
                const auto &spec = acq_ffts_[(base_idx + s) & 3];
                int m = (m0 + s) & 3;
                Complex acc(0.0f, 0.0f);
                int prev_c = 3 * m;
                Complex prev_val = spec[SEG0_BIN_START + shift + prev_c] * tbl.w_seg0[prev_c];
                for (int p = 1; p < SP_CARRIERS; ++p) {
                    int c = 12 * p + 3 * m;
                    Complex cur_val = spec[SEG0_BIN_START + shift + c] * tbl.w_seg0[c];
                    acc += cur_val * std::conj(prev_val);
                    prev_val = cur_val;
                }
                total += std::abs(acc);
            }
            if (total > best_score) {
                second_score = best_score;
                best_score = total;
                best_shift = shift;
                best_m0 = m0;
            } else if (total > second_score) {
                second_score = total;
            }
        }
    }

    // Require clear peak above runner-up
    if (second_score > 0.0f && best_score / second_score > 1.35f) {
        int expected_m_now = (best_m0 + 4) & 3;
        if (best_shift == last_cand_shift_ && expected_m_now == ((last_cand_m0_ + 1) & 3)) {
            acq_agree_++;
        } else {
            acq_agree_ = 1;
        }
        last_cand_shift_ = best_shift;
        last_cand_m0_ = expected_m_now;

        if (acq_agree_ >= 2) {
            double carrier_hz = ISDBT_BASE_FS / FFT_SIZE;
            if (best_shift != 0) {
                // Fold integer CFO into fine NCO so 1seg sits dead-center in LPF
                // and eliminates inter-symbol cyclic-prefix phase jumps (2pi*int_cfo*GI/N)!
                fine_cfo_hz_ += best_shift * carrier_hz;
                int_cfo_ = 0;
                // Wait a few symbols for the new NCO frequency to flush through the LPF/buffer
                acq_sym_count_ = 0;
                acq_agree_ = 0;
                last_cand_shift_ = 9999;
                last_cand_m0_ = -1;
                total_cfo_hz_ = static_cast<float>(fine_cfo_hz_);
                return false;
            }
            ofdm_locked_ = true;
            int_cfo_ = 0;
            sym_mod4_ = expected_m_now;
            h_valid_.fill(false);
            h_init_syms_ = 0;
            unlock_counter_ = 0;
            total_cfo_hz_ = static_cast<float>(fine_cfo_hz_);
            return true;
        }
    } else {
        acq_agree_ = 0;
    }

    // If acquisition stalls for too many symbols, re-run GI sync
    if (acq_sym_count_ > 40) {
        gi_locked_ = false;
        acq_sym_count_ = 0;
    }
    return false;
}

void OfdmSync::track_and_equalize(const Complex *freq_shifted, OfdmSymbol &out) {
    const auto &tbl = AribTables::instance();
    int m = sym_mod4_ & 3;
    out.sym_mod4 = m;

    // 1. Measure raw channel response at the 36 SP carriers of this symbol
    std::array<Complex, SP_CARRIERS> sp_meas{};
    std::array<int, SP_CARRIERS> sp_c{};
    for (int p = 0; p < SP_CARRIERS; ++p) {
        int c = 12 * p + 3 * m;
        sp_c[p] = c;
        Complex rx = freq_shifted[SEG0_BIN_START + int_cfo_ + c];
        sp_meas[p] = rx / tbl.w_seg0[c];
    }

    // 2. Estimate CPE (common phase error) and linear frequency phase slope (timing/SCO error)
    // Couple the 4 SP subgrids (m=0,1,2,3) by comparing against the interpolated neighbor subgrids
    // (0.5*(h_grid_[g-1] + h_grid_[g+1])) so all 4 subgrids stay locked in phase & timing forever!
    Complex cpe_sum(0.0f, 0.0f);
    Complex slope_sum(0.0f, 0.0f);
    bool have_ref = false;
    Complex prev_diff(0.0f, 0.0f);
    bool have_prev_diff = false;
    for (int p = 0; p < SP_CARRIERS; ++p) {
        int g = sp_c[p] / 3;
        Complex ref(0.0f, 0.0f);
        bool ok = false;
        if (g >= 1 && g + 1 < SP_GRID && h_valid_[g - 1] && h_valid_[g + 1]) {
            ref = 0.5f * (h_grid_[g - 1] + h_grid_[g + 1]);
            ok = true;
        } else if (h_valid_[g]) {
            ref = h_grid_[g];
            ok = true;
        }
        if (ok) {
            Complex diff = sp_meas[p] * std::conj(ref);
            cpe_sum += diff;
            if (have_prev_diff) {
                slope_sum += diff * std::conj(prev_diff);
            }
            prev_diff = diff;
            have_prev_diff = true;
            have_ref = true;
        }
    }

    float cpe_ang = 0.0f;
    float slope_ang = 0.0f;
    if (have_ref && std::abs(cpe_sum) > 1e-6f) {
        cpe_ang = std::arg(cpe_sum);
        if (std::abs(slope_sum) > 1e-6f) {
            slope_ang = std::arg(slope_sum); // radians per 12 carriers
        }

        // Remove CPE and slope from current SP measurements before updating grid
        float slope_per_carrier = slope_ang / 12.0f;
        for (int p = 0; p < SP_CARRIERS; ++p) {
            float dc = static_cast<float>(sp_c[p] - DC_LOCAL_IDX);
            float ang = -(cpe_ang + slope_per_carrier * dc);
            Complex derot(std::cos(ang), std::sin(ang));
            sp_meas[p] *= derot;
        }

        // Drive fine CFO loop from CPE (h_grid_ updates every 4 symbols!)
        double sym_dur = static_cast<double>(FFT_SIZE + gi_len_) / ISDBT_BASE_FS;
        double cpe_hz = cpe_ang / (TWO_PI * 4.0 * sym_dur);
        if (std::fabs(cpe_hz) < 400.0) {
            fine_cfo_hz_ += 0.20 * cpe_hz;
        }

        // Drive SCO / timing loop from linear phase slope across frequency
        // Phase slope of 1 sample timing shift = 2pi / 1024 rad/carrier => 2pi*12/1024 rad per 12 carriers
        double timing_samples = (slope_ang * FFT_SIZE) / (TWO_PI * 12.0);
        if (h_init_syms_ > 8 && std::fabs(timing_samples) < 4.0) {
            timing_err_int_ += 0.15 * timing_samples;
            if (std::fabs(timing_err_int_) >= 1.0) {
                int step = (timing_err_int_ > 0.0) ? -1 : 1;
                next_sym_start_ += step;
                timing_err_int_ -= (timing_err_int_ > 0.0) ? 1.0 : -1.0;
                // NOTE: Do NOT rotate h_grid_ here! Because sp_meas is derotated by slope_per_carrier
                // before updating h_grid_, h_grid_ stays anchored at the target FFT timing.
                // Stepping next_sym_start_ pulls future symbols directly back onto h_grid_'s timing.
            }
            // Integral term tracks clock ppm error smoothly
            sco_int_ += 0.003 * timing_samples;
            sco_ppm_ = std::clamp(sco_int_ * 10.0, -150.0, 150.0);
        }
    }

    // 3. Update channel estimate grid (every 3rd carrier) and measure SNR/MER
    float sig_pow = 0.0f;
    float noise_pow = 0.0f;
    int noise_cnt = 0;
    for (int p = 0; p < SP_CARRIERS; ++p) {
        int g = sp_c[p] / 3;
        if (!h_valid_[g]) {
            h_grid_[g] = sp_meas[p];
            h_valid_[g] = true;
        } else {
            Complex err = sp_meas[p] - h_grid_[g];
            sig_pow += std::norm(h_grid_[g]);
            noise_pow += std::norm(err);
            noise_cnt++;
            h_grid_[g] += 0.25f * err;
        }
    }
    h_init_syms_++;

    // 4. Interpolate channel estimate across all 432 carriers of Segment 0
    std::array<Complex, SEG0_CARRIERS> H{};
    // Linearly interpolate between valid SP grid entries (spacing = 3 carriers)
    int last_valid = -1;
    for (int g = 0; g < SP_GRID; ++g) {
        if (h_valid_[g]) {
            int c_cur = g * 3;
            H[c_cur] = h_grid_[g];
            if (last_valid < 0) {
                // Fill left edge
                for (int c = 0; c < c_cur; ++c) H[c] = h_grid_[g];
            } else {
                int c_prev = last_valid * 3;
                int span = c_cur - c_prev;
                for (int c = c_prev + 1; c < c_cur; ++c) {
                    float t = static_cast<float>(c - c_prev) / static_cast<float>(span);
                    H[c] = h_grid_[last_valid] * (1.0f - t) + h_grid_[g] * t;
                }
            }
            last_valid = g;
        }
    }
    if (last_valid >= 0) {
        for (int c = last_valid * 3 + 1; c < SEG0_CARRIERS; ++c) {
            H[c] = h_grid_[last_valid];
        }
    }

    // 5. Equalize all 432 carriers (applying inverse CPE & phase slope derotation!)
    float slope_per_carrier = slope_ang / 12.0f;
    float mean_h2 = 0.0f;
    for (int c = 0; c < SEG0_CARRIERS; ++c) {
        mean_h2 += std::norm(H[c]);
    }
    mean_h2 /= static_cast<float>(SEG0_CARRIERS);
    if (mean_h2 < 1e-12f) mean_h2 = 1e-12f;

    for (int c = 0; c < SEG0_CARRIERS; ++c) {
        Complex rx = freq_shifted[SEG0_BIN_START + int_cfo_ + c];
        if (have_ref) {
            float dc = static_cast<float>(c - DC_LOCAL_IDX);
            float ang = -(cpe_ang + slope_per_carrier * dc);
            rx *= Complex(std::cos(ang), std::sin(ang));
        }
        Complex hc = H[c];
        float h2 = std::norm(hc);
        if (h2 > 1e-10f) {
            out.eq[c] = rx / hc;
        } else {
            out.eq[c] = Complex(0.0f, 0.0f);
        }
        out.csi[c] = h2 / mean_h2;
    }

    // Extract raw (CPE/slope-corrected, un-divided or equalized) TMCC carriers
    for (int k = 0; k < TMCC_CARRIERS; ++k) {
        int c = TMCC_LOCAL[k];
        out.tmcc_raw[k] = out.eq[c];
        out.tmcc_csi[k] = out.csi[c];
    }

    // 6. Update SNR / MER estimates
    if (noise_cnt > 10 && noise_pow > 1e-12f) {
        // Account for EMA factor alpha=0.25: E[|x_k - h_{k-1}|^2] ≈ (1 + alpha/2) * sigma^2
        float inst_snr = 10.0f * std::log10((sig_pow / noise_pow) * (1.0f + 0.125f));
        // Pilot boost is (4/3)^2 = 16/9 ≈ +2.5 dB above data carriers
        float inst_mer = inst_snr - 2.5f;
        snr_db_ = (h_init_syms_ <= 8) ? inst_snr : (0.9f * snr_db_ + 0.1f * inst_snr);
        mer_db_ = (h_init_syms_ <= 8) ? inst_mer : (0.9f * mer_db_ + 0.1f * inst_mer);
    }
    out.snr_db = snr_db_;
    out.mer_db = mer_db_;

    // Watchdog: if SNR collapses for many consecutive symbols, cleanly reset and re-acquire
    if (h_init_syms_ > 20 && snr_db_ < 0.0f) {
        unlock_counter_++;
        if (unlock_counter_ > 32) {
            ofdm_locked_ = false;
            gi_locked_ = false;
            int_cfo_ = 0;
            fine_cfo_hz_ = 0.0;
            sco_ppm_ = 0.0;
            sco_int_ = 0.0;
            timing_err_int_ = 0.0;
            unlock_counter_ = 0;
        }
    } else if (snr_db_ > 2.0f) {
        unlock_counter_ = 0;
    }
}

} // namespace isdbt
