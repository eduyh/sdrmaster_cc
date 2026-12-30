#include "include/ft8_demod.h"

#include "ft8_lib/constants.h"
#include "ft8_lib/crc.h"
#include "ft8_lib/encode.h"
#include "ft8_lib/ldpc.h"
#include "ft8_lib/message.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr double TWO_PI = 6.28318530717958647692;
constexpr double FS_OUT = 6400.0;        // Exact: 1024 samples = 160 ms FT8 symbol
constexpr int SAMPLES_PER_SYM = 1024;
constexpr int TIME_OSR = 4;              // 4x time oversampling
constexpr int HOP_SAMPLES = SAMPLES_PER_SYM / TIME_OSR; // 256 samples = 40 ms
constexpr int FFT_LOG2 = 12;
constexpr int FFT_N = 4096;              // 4x freq oversampling -> 1.5625 Hz/bin (4 bins/tone)
constexpr int FREQ_OSR = 4;
constexpr float BIN_HZ = static_cast<float>(FS_OUT / FFT_N); // 1.5625 Hz
constexpr int NUM_BINS = 1920;           // 0 .. 3000 Hz
constexpr int MAX_TIME_STEPS = 390;      // 15.6 seconds @ 40 ms/step
constexpr int MAX_AUDIO_SAMPLES = MAX_TIME_STEPS * HOP_SAMPLES; // 99840 samples
constexpr int WF_BINS = 256;             // 200 .. 3000 Hz

// Rational 48000 -> 6400 Hz resampler (x2 upsample -> 96 kHz, 151-tap Blackman LPF @ 3100 Hz, /15)
class Resampler48to6k4 {
public:
    Resampler48to6k4() {
        constexpr int TAPS = 151;
        coeffs_.assign(TAPS, 0.0f);
        hist_.assign(TAPS, 0.0f);
        double fc = 3100.0 / 96000.0;
        int mid = (TAPS - 1) / 2;
        double sum = 0.0;
        for (int i = 0; i < TAPS; ++i) {
            double n = static_cast<double>(i - mid);
            double sinc = (n == 0.0) ? (2.0 * fc) : (std::sin(TWO_PI * fc * n) / (M_PI * n));
            double w = 0.42 - 0.5 * std::cos(TWO_PI * i / (TAPS - 1))
                            + 0.08 * std::cos(4.0 * M_PI * i / (TAPS - 1));
            coeffs_[static_cast<size_t>(i)] = static_cast<float>(sinc * w);
            sum += coeffs_[static_cast<size_t>(i)];
        }
        // Gain x2 to compensate for zero-insertion
        for (float &c : coeffs_) c = static_cast<float>(c * 2.0 / sum);
    }

    void reset() {
        std::fill(hist_.begin(), hist_.end(), 0.0f);
        pos_ = 0;
        phase_ = 0;
    }

    template <typename OutFn>
    void process(float x, OutFn &&emit) {
        const float pair[2] = {x, 0.0f};
        for (int k = 0; k < 2; ++k) {
            hist_[static_cast<size_t>(pos_)] = pair[k];
            if (++pos_ >= static_cast<int>(hist_.size())) pos_ = 0;
            if (++phase_ >= 15) {
                phase_ = 0;
                float acc = 0.0f;
                int idx = pos_ - 1;
                const int n = static_cast<int>(coeffs_.size());
                if (idx < 0) idx = n - 1;
                for (int t = 0; t < n; ++t) {
                    acc += hist_[static_cast<size_t>(idx)] * coeffs_[static_cast<size_t>(t)];
                    if (--idx < 0) idx = n - 1;
                }
                emit(acc);
            }
        }
    }

private:
    std::vector<float> coeffs_;
    std::vector<float> hist_;
    int pos_ = 0;
    int phase_ = 0;
};

struct Candidate {
    float score;
    int t_off;   // spectrogram index of symbol 0
    int f_bin;   // bin index of tone 0 (1.5625 Hz/bin)
};

struct DecodedSignal {
    uint8_t payload[10]{};
    int t_off = 0;
    int f_bin = 0;
};

struct SpectrogramSnapshot {
    int64_t slot_id = 0;
    double slot_epoch = 0.0;
    int num_steps = 0;
    std::vector<float> mag_db;    // [num_steps * NUM_BINS]
    std::vector<float> audio_6k4; // aligned so step t corresponds to sample [t*HOP .. t*HOP + SAMPLES_PER_SYM)
};

static inline float max4(float a, float b, float c, float d) {
    return std::max(std::max(a, b), std::max(c, d));
}

static void split_message_fields(const std::string &text, char call_to[20], char call_de[20], char extra[20]) {
    call_to[0] = call_de[0] = extra[0] = '\0';
    std::istringstream iss(text);
    std::string w1, w2, w3;
    if (iss >> w1) std::strncpy(call_to, w1.c_str(), 19);
    if (iss >> w2) std::strncpy(call_de, w2.c_str(), 19);
    if (iss >> w3) {
        std::string rest;
        std::getline(iss, rest);
        w3 += rest;
        std::strncpy(extra, w3.c_str(), 19);
    }
    call_to[19] = call_de[19] = extra[19] = '\0';
}

// Compute rectangular-window zero-padded 4096-pt spectrogram from 6.4 kHz audio buffer
// Matches the live sliding-window indexing: step t covers audio[t*HOP - 768 .. t*HOP + 256).
static void build_spectrogram_from_audio(
    const std::vector<float> &audio_6k4,
    FFTSetup fft_setup,
    std::vector<float> &out_mag_db,
    int &out_steps
) {
    if (audio_6k4.size() < HOP_SAMPLES) {
        out_steps = 0;
        out_mag_db.clear();
        return;
    }
    int steps = static_cast<int>(audio_6k4.size() / HOP_SAMPLES);
    steps = std::min(steps, MAX_TIME_STEPS);
    out_steps = steps;
    out_mag_db.assign(static_cast<size_t>(steps * NUM_BINS), -90.0f);

    std::array<float, FFT_N> re{};
    std::array<float, FFT_N> im{};
    constexpr float NORM = 1.0f / (SAMPLES_PER_SYM * 0.5f);
    constexpr float NORM2 = NORM * NORM;
    constexpr int LEFT_PAD = SAMPLES_PER_SYM - HOP_SAMPLES; // 768 samples

    for (int t = 0; t < steps; ++t) {
        const int s0 = t * HOP_SAMPLES - LEFT_PAD;
        std::fill(re.begin(), re.end(), 0.0f);
        std::fill(im.begin(), im.end(), 0.0f);
        for (int i = 0; i < SAMPLES_PER_SYM; ++i) {
            int idx = s0 + i;
            if (idx >= 0 && idx < static_cast<int>(audio_6k4.size())) {
                re[static_cast<size_t>(i)] = audio_6k4[static_cast<size_t>(idx)];
            }
        }

        DSPSplitComplex sp{re.data(), im.data()};
        vDSP_fft_zip(fft_setup, &sp, 1, FFT_LOG2, FFT_FORWARD);

        float *row = out_mag_db.data() + static_cast<size_t>(t * NUM_BINS);
        for (int b = 0; b < NUM_BINS; ++b) {
            float p = (re[static_cast<size_t>(b)] * re[static_cast<size_t>(b)] +
                       im[static_cast<size_t>(b)] * im[static_cast<size_t>(b)]) * NORM2;
            row[b] = 10.0f * std::log10(std::max(p, 1e-16f));
        }
    }
}

// Coherent symbol-by-symbol tone subtraction to unmask weaker overlapping stations in Pass 2
static void subtract_decoded_signal(std::vector<float> &audio, const DecodedSignal &rec) {
    uint8_t tones[FT8_NN]{};
    ft8_encode(rec.payload, tones);

    const float base_hz = static_cast<float>(rec.f_bin) * BIN_HZ;
    const int n_audio = static_cast<int>(audio.size());
    constexpr float TONE_STEP_HZ = static_cast<float>(FS_OUT / SAMPLES_PER_SYM); // 6.25 Hz
    constexpr float INV_N2 = 2.0f / static_cast<float>(SAMPLES_PER_SYM);
    constexpr int LEFT_PAD = SAMPLES_PER_SYM - HOP_SAMPLES; // 768 samples

    for (int sym = 0; sym < FT8_NN; ++sym) {
        const int s0 = (rec.t_off + sym * TIME_OSR) * HOP_SAMPLES - LEFT_PAD;
        if (s0 < 0 || s0 + SAMPLES_PER_SYM > n_audio) continue;

        const double fk = static_cast<double>(base_hz + static_cast<float>(tones[sym]) * TONE_STEP_HZ);
        const double w = TWO_PI * fk / FS_OUT;
        const double cw = std::cos(w);
        const double sw = std::sin(w);

        double cr = 1.0, sr = 0.0;
        double c_sum = 0.0, s_sum = 0.0;
        for (int i = 0; i < SAMPLES_PER_SYM; ++i) {
            double x = static_cast<double>(audio[static_cast<size_t>(s0 + i)]);
            c_sum += x * cr;
            s_sum += x * sr;
            double ncr = cr * cw - sr * sw;
            double nsr = cr * sw + sr * cw;
            cr = ncr;
            sr = nsr;
        }

        const double a = c_sum * static_cast<double>(INV_N2);
        const double b = s_sum * static_cast<double>(INV_N2);
        cr = 1.0;
        sr = 0.0;
        for (int i = 0; i < SAMPLES_PER_SYM; ++i) {
            audio[static_cast<size_t>(s0 + i)] -= static_cast<float>(a * cr + b * sr);
            double ncr = cr * cw - sr * sw;
            double nsr = cr * sw + sr * cw;
            cr = ncr;
            sr = nsr;
        }
    }
}

static void decode_single_pass(
    const std::vector<float> &mag_db,
    int num_steps,
    double slot_epoch,
    int max_candidates,
    std::set<std::string> &seen_payloads,
    std::vector<DecodedSignal> &new_signals,
    Ft8MessageCallback cb,
    void *ud,
    int &out_decoded_count
) {
    new_signals.clear();
    if (num_steps < FT8_NN * TIME_OSR - 10) return;

    // 1. Estimate per-bin lower-tertile noise floor
    std::vector<float> bin_noise(NUM_BINS, -60.0f);
    std::vector<float> tmp;
    tmp.reserve(static_cast<size_t>(num_steps));
    for (int f = 0; f < NUM_BINS; ++f) {
        tmp.clear();
        for (int t = 0; t < num_steps; t += 2) {
            tmp.push_back(mag_db[static_cast<size_t>(t * NUM_BINS + f)]);
        }
        if (!tmp.empty()) {
            std::nth_element(tmp.begin(), tmp.begin() + tmp.size() / 3, tmp.end());
            bin_noise[static_cast<size_t>(f)] = tmp[tmp.size() / 3];
        }
    }

    auto spec_at = [&](int t, int f) -> float {
        if (t < 0 || t >= num_steps || f < 0 || f >= NUM_BINS) return -90.0f;
        return mag_db[static_cast<size_t>(t * NUM_BINS + f)];
    };

    static constexpr int sync_offsets[3] = {0, 36, 72};

    auto eval_costas = [&](int t0, int f0) -> float {
        float sync_score = 0.0f;
        int valid_cnt = 0;
        for (int g = 0; g < 3; ++g) {
            for (int k = 0; k < 7; ++k) {
                int ts = t0 + (sync_offsets[g] + k) * TIME_OSR;
                if (ts < 0 || ts >= num_steps) continue;
                int tone = kFT8_Costas_pattern[k];
                int fb = f0 + tone * FREQ_OSR;
                float on = spec_at(ts, fb);
                float off_l = (tone > 0) ? spec_at(ts, fb - FREQ_OSR) : spec_at(ts, fb + 2 * FREQ_OSR);
                float off_r = (tone < 6) ? spec_at(ts, fb + FREQ_OSR) : spec_at(ts, fb - 2 * FREQ_OSR);
                float freq_bg = 0.5f * (off_l + off_r);
                float time_bg = 0.5f * (spec_at(ts - TIME_OSR, fb) + spec_at(ts + TIME_OSR, fb));
                sync_score += on - 0.5f * (freq_bg + time_bg);
                valid_cnt++;
            }
        }
        return (valid_cnt >= 14) ? (sync_score / static_cast<float>(valid_cnt)) : -100.0f;
    };

    // 2. Costas 7x7 candidate search across freq [200..2950 Hz] and dt [-2.0..+2.5 s]
    constexpr int F_MIN = static_cast<int>(200.0f / BIN_HZ);
    constexpr int F_MAX = NUM_BINS - 8 * FREQ_OSR - 4;
    const int t_min = -50; // -2.0 s @ 40 ms/step
    const int t_max = std::max(t_min, num_steps - (FT8_NN - 2) * TIME_OSR);

    std::vector<Candidate> cands;
    cands.reserve(4096);

    for (int t0 = t_min; t0 <= t_max; ++t0) {
        for (int f0 = F_MIN; f0 <= F_MAX; f0 += 2) { // 3.125 Hz coarse step; fine 1.5625 Hz refined below
            float norm_score = eval_costas(t0, f0);
            if (norm_score > 1.0f) {
                cands.push_back(Candidate{norm_score, t0, f0});
            }
        }
    }

    std::sort(cands.begin(), cands.end(), [](const Candidate &a, const Candidate &b) {
        return a.score > b.score;
    });

    // Non-maximum suppression (6.25 Hz x 80 ms)
    std::vector<Candidate> selected;
    selected.reserve(static_cast<size_t>(max_candidates));
    for (const auto &c : cands) {
        bool clash = false;
        for (const auto &s : selected) {
            if (std::abs(c.f_bin - s.f_bin) <= 4 && std::abs(c.t_off - s.t_off) <= 2) {
                clash = true;
                break;
            }
        }
        if (!clash) {
            selected.push_back(c);
            if (static_cast<int>(selected.size()) >= max_candidates) break;
        }
    }

    ftx_callsign_hash_interface_t *hash_if = nullptr;

    // 3. 3x3 fine refinement + Max-log-MAP LLRs + dual-stage LDPC + CRC-14
    for (const auto &cand : selected) {
        int best_t = cand.t_off;
        int best_f = cand.f_bin;
        float best_score = cand.score;
        for (int dt = -1; dt <= 1; ++dt) {
            for (int df = -1; df <= 1; ++df) {
                if (dt == 0 && df == 0) continue;
                int nt = cand.t_off + dt;
                int nf = cand.f_bin + df;
                if (nf < F_MIN - 2 || nf > F_MAX + 2) continue;
                float sc = eval_costas(nt, nf);
                if (sc > best_score) {
                    best_score = sc;
                    best_t = nt;
                    best_f = nf;
                }
            }
        }

        float llr[FTX_LDPC_N];
        int llr_idx = 0;

        float sig_pwr_sum = 0.0f;
        float noise_pwr_sum = 0.0f;
        int snr_cnt = 0;

        for (int sym = 0; sym < FT8_NN; ++sym) {
            bool is_sync = (sym < 7) || (sym >= 36 && sym < 43) || (sym >= 72);
            int ts = best_t + sym * TIME_OSR;
            if (is_sync) {
                int tone = kFT8_Costas_pattern[(sym < 7) ? sym : (sym < 43 ? sym - 36 : sym - 72)];
                int fb = best_f + tone * FREQ_OSR;
                if (ts >= 0 && ts < num_steps) {
                    float s_db = spec_at(ts, fb);
                    float n_db = bin_noise[static_cast<size_t>(std::clamp(fb, 0, NUM_BINS - 1))];
                    sig_pwr_sum += std::pow(10.0f, s_db * 0.1f);
                    noise_pwr_sum += std::pow(10.0f, n_db * 0.1f);
                    snr_cnt++;
                }
                continue;
            }

            float s[8];
            for (int j = 0; j < 8; ++j) {
                int tone = kFT8_Gray_map[j];
                int fb = best_f + tone * FREQ_OSR;
                s[j] = spec_at(ts, fb);
            }
            // Max-log-MAP LLRs: positive => bit 1, negative => bit 0
            llr[llr_idx++] = max4(s[4], s[5], s[6], s[7]) - max4(s[0], s[1], s[2], s[3]);
            llr[llr_idx++] = max4(s[2], s[3], s[6], s[7]) - max4(s[0], s[1], s[4], s[5]);
            llr[llr_idx++] = max4(s[1], s[3], s[5], s[7]) - max4(s[0], s[2], s[4], s[6]);
        }

        // Normalize LLR variance to 24.0 (standard ft8_lib scaling)
        float mean = 0.0f;
        for (int i = 0; i < FTX_LDPC_N; ++i) mean += llr[i];
        mean /= static_cast<float>(FTX_LDPC_N);
        float var = 0.0f;
        for (int i = 0; i < FTX_LDPC_N; ++i) {
            float d = llr[i] - mean;
            var += d * d;
        }
        var /= static_cast<float>(FTX_LDPC_N);
        if (var < 1e-4f) continue;
        float scale = std::sqrt(24.0f / var);
        for (int i = 0; i < FTX_LDPC_N; ++i) {
            llr[i] = (llr[i] - mean) * scale;
        }

        uint8_t plain[FTX_LDPC_N]{};
        int errors = FTX_LDPC_M;
        bp_decode(llr, 50, plain, &errors);
        if (errors > 0 && errors <= 10) {
            // Rescue borderline weak signals with full sum-product LDPC
            ldpc_decode(llr, 35, plain, &errors);
        }
        if (errors != 0) continue;

        // Pack first 91 bits MSB-first into a91[12]
        uint8_t a91[FTX_LDPC_K_BYTES]{};
        for (int i = 0; i < FTX_LDPC_K; ++i) {
            if (plain[i]) {
                a91[i / 8] |= static_cast<uint8_t>(0x80u >> (i % 8));
            }
        }

        uint16_t crc_rx = ftx_extract_crc(a91);
        uint8_t msg_crc[FTX_LDPC_K_BYTES]{};
        std::memcpy(msg_crc, a91, 10);
        msg_crc[9] &= 0xF8u;
        msg_crc[10] = 0;
        uint16_t crc_calc = ftx_compute_crc(msg_crc, 96 - 14);
        if (crc_rx != crc_calc) continue;

        std::string key(reinterpret_cast<const char *>(msg_crc), 10);
        if (!seen_payloads.insert(key).second) continue;

        ftx_message_t msg{};
        ftx_message_init(&msg);
        std::memcpy(msg.payload, msg_crc, 10);
        char text[FTX_MAX_MESSAGE_LENGTH + 8]{};
        ftx_message_offsets_t offsets{};
        ftx_message_rc_t rc = ftx_message_decode(&msg, hash_if, text, &offsets);
        if (rc != FTX_MESSAGE_RC_OK || text[0] == '\0') continue;

        // Compute SNR normalized to 2500 Hz reference bandwidth (rectangular 160 ms symbol ENBW = 6.25 Hz)
        float snr_db = -20.0f;
        if (snr_cnt > 0 && noise_pwr_sum > 0.0f) {
            float sig_avg = std::max(sig_pwr_sum / snr_cnt - noise_pwr_sum / snr_cnt, 1e-12f);
            float noise_avg = std::max(noise_pwr_sum / snr_cnt, 1e-12f);
            snr_db = 10.0f * std::log10(sig_avg / noise_avg) + 10.0f * std::log10(6.25f / 2500.0f);
            snr_db = std::clamp(snr_db, -28.0f, 35.0f);
        }

        DecodedSignal rec{};
        std::memcpy(rec.payload, msg_crc, 10);
        rec.t_off = best_t;
        rec.f_bin = best_f;
        new_signals.push_back(rec);

        Ft8Message out{};
        out.utc_epoch_sec = slot_epoch;
        out.snr_db = snr_db;
        out.dt_sec = static_cast<float>(best_t) * 0.040f - 0.5f;
        out.freq_hz = static_cast<float>(best_f) * BIN_HZ;
        std::strncpy(out.text, text, sizeof(out.text) - 1);
        split_message_fields(text, out.call_to, out.call_de, out.extra);

        out_decoded_count++;
        if (cb) cb(&out, ud);
    }
}

static void decode_snapshot(
    const SpectrogramSnapshot &snap,
    FFTSetup fft_setup,
    Ft8MessageCallback cb,
    void *ud,
    int &out_decoded_count
) {
    out_decoded_count = 0;
    std::set<std::string> seen_payloads;
    std::vector<DecodedSignal> pass1_signals;

    // Pass 1: primary search (220 candidates)
    decode_single_pass(
        snap.mag_db,
        snap.num_steps,
        snap.slot_epoch,
        220,
        seen_payloads,
        pass1_signals,
        cb,
        ud,
        out_decoded_count
    );

    // Pass 2: coherent waveform subtraction to dig out weaker overlapping stations
    if (!pass1_signals.empty() && !snap.audio_6k4.empty() && fft_setup != nullptr) {
        std::vector<float> audio_clean = snap.audio_6k4;
        for (const auto &rec : pass1_signals) {
            subtract_decoded_signal(audio_clean, rec);
        }
        std::vector<float> mag_db2;
        int steps2 = 0;
        build_spectrogram_from_audio(audio_clean, fft_setup, mag_db2, steps2);
        std::vector<DecodedSignal> pass2_signals;
        decode_single_pass(
            mag_db2,
            steps2,
            snap.slot_epoch,
            140,
            seen_payloads,
            pass2_signals,
            cb,
            ud,
            out_decoded_count
        );
    }
}

} // namespace

struct Ft8DemodContext {
    std::mutex mutex;
    Resampler48to6k4 resampler;

    FFTSetup fft_setup = nullptr;
    FFTSetup worker_fft_setup = nullptr;
    std::array<float, FFT_N> fft_re{};
    std::array<float, FFT_N> fft_im{};

    // Sliding 1024-sample window updated every 256 samples (40 ms)
    std::array<float, SAMPLES_PER_SYM> win_buf{};
    int hop_pos = 0;

    // Current slot spectrogram + 6.4 kHz audio for 2-pass subtraction
    int64_t current_slot_id = -1;
    double current_slot_epoch = 0.0;
    int current_step = 0;
    std::vector<float> cur_mag_db;
    std::vector<float> cur_audio_6k4;
    bool slot_dispatched = false;

    // Live waterfall row (256 bins covering 200..3000 Hz)
    std::array<float, WF_BINS> wf_row_db{};
    float signal_level = 0.0f;

    // Callbacks & stats
    Ft8MessageCallback cb = nullptr;
    void *ud = nullptr;
    std::atomic<bool> decoding{false};
    std::atomic<uint64_t> total_decoded{0};
    std::atomic<int> last_slot_decoded{0};
    float slot_progress = 0.0f;
    int slot_seconds_remaining = 15;

    // Worker thread for non-blocking decoding
    std::thread worker;
    std::mutex work_mutex;
    std::condition_variable work_cv;
    bool stop_worker = false;
    bool has_pending_work = false;
    SpectrogramSnapshot pending_snap;

    Ft8DemodContext() {
        fft_setup = vDSP_create_fftsetup(FFT_LOG2, kFFTRadix2);        // 2^12 = 4096
        worker_fft_setup = vDSP_create_fftsetup(FFT_LOG2, kFFTRadix2); // Dedicated worker FFT for pass 2
        cur_mag_db.assign(static_cast<size_t>(MAX_TIME_STEPS * NUM_BINS), -90.0f);
        cur_audio_6k4.reserve(MAX_AUDIO_SAMPLES);
        wf_row_db.fill(-90.0f);
        worker = std::thread([this]() { worker_loop(); });
    }

    ~Ft8DemodContext() {
        {
            std::lock_guard<std::mutex> lock(work_mutex);
            stop_worker = true;
        }
        work_cv.notify_all();
        if (worker.joinable()) worker.join();
        if (worker_fft_setup) {
            vDSP_destroy_fftsetup(worker_fft_setup);
            worker_fft_setup = nullptr;
        }
        if (fft_setup) {
            vDSP_destroy_fftsetup(fft_setup);
            fft_setup = nullptr;
        }
    }

    void worker_loop() {
        while (true) {
            SpectrogramSnapshot snap;
            {
                std::unique_lock<std::mutex> lock(work_mutex);
                work_cv.wait(lock, [this]() { return stop_worker || has_pending_work; });
                if (stop_worker) return;
                snap = std::move(pending_snap);
                has_pending_work = false;
            }
            decoding.store(true);
            Ft8MessageCallback local_cb = nullptr;
            void *local_ud = nullptr;
            {
                std::lock_guard<std::mutex> lock(mutex);
                local_cb = cb;
                local_ud = ud;
            }
            int found = 0;
            decode_snapshot(snap, worker_fft_setup, local_cb, local_ud, found);
            last_slot_decoded.store(found);
            total_decoded.fetch_add(static_cast<uint64_t>(found));
            decoding.store(false);
        }
    }

    void dispatch_current_slot_async() {
        if (current_step < 200 || slot_dispatched) return;
        slot_dispatched = true;
        SpectrogramSnapshot snap;
        snap.slot_id = current_slot_id;
        snap.slot_epoch = current_slot_epoch;
        snap.num_steps = current_step;
        snap.mag_db.assign(cur_mag_db.begin(), cur_mag_db.begin() + static_cast<size_t>(current_step * NUM_BINS));
        snap.audio_6k4 = cur_audio_6k4;
        {
            std::lock_guard<std::mutex> lock(work_mutex);
            pending_snap = std::move(snap);
            has_pending_work = true;
        }
        work_cv.notify_one();
    }

    void start_new_slot(int64_t slot_id, double pos_in_slot = 0.0) {
        current_slot_id = slot_id;
        current_slot_epoch = static_cast<double>(slot_id) * 15.0;
        current_step = 0;
        slot_dispatched = false;
        std::fill(cur_mag_db.begin(), cur_mag_db.end(), -90.0f);
        cur_audio_6k4.clear();

        // If starting mid-slot, zero-pad so step t and audio sample t*HOP align with UTC slot start (0.00 s)
        if (pos_in_slot > 0.05 && pos_in_slot < 14.0) {
            int pad_steps = std::clamp(static_cast<int>(std::floor(pos_in_slot / 0.040)), 0, MAX_TIME_STEPS - 20);
            current_step = pad_steps;
            cur_audio_6k4.assign(static_cast<size_t>(pad_steps * HOP_SAMPLES), 0.0f);
        }
    }

    void compute_fft_step() {
        // Rectangular window preserves exact 6.25 Hz tone orthogonality (+1.76 dB SNR vs Hann)
        std::memcpy(fft_re.data(), win_buf.data(), SAMPLES_PER_SYM * sizeof(float));
        std::memset(fft_re.data() + SAMPLES_PER_SYM, 0, (FFT_N - SAMPLES_PER_SYM) * sizeof(float));
        std::fill(fft_im.begin(), fft_im.end(), 0.0f);

        DSPSplitComplex sp{fft_re.data(), fft_im.data()};
        vDSP_fft_zip(fft_setup, &sp, 1, FFT_LOG2, FFT_FORWARD);

        float peak_amp = 0.0f;
        constexpr float NORM = 1.0f / (SAMPLES_PER_SYM * 0.5f);
        constexpr float NORM2 = NORM * NORM;
        if (current_step < MAX_TIME_STEPS) {
            float *row = cur_mag_db.data() + static_cast<size_t>(current_step * NUM_BINS);
            for (int b = 0; b < NUM_BINS; ++b) {
                float p = (fft_re[static_cast<size_t>(b)] * fft_re[static_cast<size_t>(b)] +
                           fft_im[static_cast<size_t>(b)] * fft_im[static_cast<size_t>(b)]) * NORM2;
                float db = 10.0f * std::log10(std::max(p, 1e-16f));
                row[b] = db;
                if (p > peak_amp) peak_amp = p;
            }
            current_step++;
        }
        signal_level = 0.7f * signal_level + 0.3f * std::sqrt(std::max(peak_amp, 0.0f));

        // Update 256-bin waterfall row (200..3000 Hz)
        constexpr int B_MIN = static_cast<int>(200.0f / BIN_HZ);
        constexpr int B_MAX = NUM_BINS - 1;
        for (int i = 0; i < WF_BINS; ++i) {
            int b0 = B_MIN + (i * (B_MAX - B_MIN)) / WF_BINS;
            int b1 = std::min(B_MAX, std::max(b0 + 1, B_MIN + ((i + 1) * (B_MAX - B_MIN)) / WF_BINS));
            float mx = -160.0f;
            for (int b = b0; b < b1; ++b) {
                float p = (fft_re[static_cast<size_t>(b)] * fft_re[static_cast<size_t>(b)] +
                           fft_im[static_cast<size_t>(b)] * fft_im[static_cast<size_t>(b)]) * NORM2;
                float db = 10.0f * std::log10(std::max(p, 1e-16f));
                if (db > mx) mx = db;
            }
            wf_row_db[static_cast<size_t>(i)] = mx;
        }
    }
};

extern "C" {

Ft8DemodContext *ft8_demod_create(void) {
    return new Ft8DemodContext();
}

void ft8_demod_destroy(Ft8DemodContext *ctx) {
    delete ctx;
}

void ft8_demod_reset(Ft8DemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->resampler.reset();
    ctx->win_buf.fill(0.0f);
    ctx->hop_pos = 0;
    ctx->current_slot_id = -1;
    ctx->current_step = 0;
    ctx->slot_dispatched = false;
    std::fill(ctx->cur_mag_db.begin(), ctx->cur_mag_db.end(), -90.0f);
    ctx->cur_audio_6k4.clear();
    ctx->wf_row_db.fill(-90.0f);
    ctx->total_decoded.store(0);
    ctx->last_slot_decoded.store(0);
}

void ft8_demod_set_callback(Ft8DemodContext *ctx, Ft8MessageCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void ft8_demod_feed_audio_48k(
    Ft8DemodContext *ctx,
    const float *mono,
    int count,
    double utc_epoch_sec
) {
    if (!ctx || !mono || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);

    int64_t slot_id = static_cast<int64_t>(std::floor(utc_epoch_sec / 15.0));
    double pos_in_slot = utc_epoch_sec - static_cast<double>(slot_id) * 15.0;
    ctx->slot_progress = static_cast<float>(std::clamp(pos_in_slot / 15.0, 0.0, 1.0));
    ctx->slot_seconds_remaining = std::clamp(static_cast<int>(std::ceil(15.0 - pos_in_slot)), 0, 15);

    if (ctx->current_slot_id < 0) {
        ctx->start_new_slot(slot_id, pos_in_slot);
    } else if (slot_id != ctx->current_slot_id) {
        ctx->dispatch_current_slot_async();
        ctx->start_new_slot(slot_id, 0.0);
    }

    for (int i = 0; i < count; ++i) {
        ctx->resampler.process(mono[i], [&](float y) {
            if (ctx->cur_audio_6k4.size() < MAX_AUDIO_SAMPLES) {
                ctx->cur_audio_6k4.push_back(y);
            }
            ctx->win_buf[static_cast<size_t>(SAMPLES_PER_SYM - HOP_SAMPLES + ctx->hop_pos)] = y;
            ctx->hop_pos++;
            if (ctx->hop_pos >= HOP_SAMPLES) {
                ctx->hop_pos = 0;
                ctx->compute_fft_step();
                std::memmove(
                    ctx->win_buf.data(),
                    ctx->win_buf.data() + HOP_SAMPLES,
                    static_cast<size_t>(SAMPLES_PER_SYM - HOP_SAMPLES) * sizeof(float)
                );
            }
        });
    }

    if (pos_in_slot >= 14.85 && !ctx->slot_dispatched) {
        ctx->dispatch_current_slot_async();
    }
}

void ft8_demod_force_decode_now(Ft8DemodContext *ctx, double utc_epoch_sec) {
    if (!ctx) return;
    SpectrogramSnapshot snap;
    Ft8MessageCallback local_cb = nullptr;
    void *local_ud = nullptr;
    {
        std::lock_guard<std::mutex> lock(ctx->mutex);
        snap.slot_id = ctx->current_slot_id >= 0 ? ctx->current_slot_id : static_cast<int64_t>(std::floor(utc_epoch_sec / 15.0));
        snap.slot_epoch = utc_epoch_sec;
        snap.num_steps = ctx->current_step;
        snap.mag_db.assign(ctx->cur_mag_db.begin(), ctx->cur_mag_db.begin() + static_cast<size_t>(ctx->current_step * NUM_BINS));
        snap.audio_6k4 = ctx->cur_audio_6k4;
        local_cb = ctx->cb;
        local_ud = ctx->ud;
    }
    ctx->decoding.store(true);
    int found = 0;
    decode_snapshot(snap, ctx->worker_fft_setup, local_cb, local_ud, found);
    ctx->last_slot_decoded.store(found);
    ctx->total_decoded.fetch_add(static_cast<uint64_t>(found));
    ctx->decoding.store(false);
}

void ft8_demod_get_status(Ft8DemodContext *ctx, Ft8Status *out) {
    if (!ctx || !out) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->slot_progress = ctx->slot_progress;
    out->slot_seconds_remaining = ctx->slot_seconds_remaining;
    out->decoding = ctx->decoding.load();
    out->total_decoded = ctx->total_decoded.load();
    out->last_slot_decoded = ctx->last_slot_decoded.load();
    out->signal_level = ctx->signal_level;
}

void ft8_demod_get_waterfall_row(Ft8DemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (bins == WF_BINS) {
        std::memcpy(out_db, ctx->wf_row_db.data(), WF_BINS * sizeof(float));
        return;
    }
    for (int i = 0; i < bins; ++i) {
        int src = (i * WF_BINS) / bins;
        out_db[i] = ctx->wf_row_db[static_cast<size_t>(std::clamp(src, 0, WF_BINS - 1))];
    }
}

} // extern "C"
