#include "include/pano_scanner.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <map>
#include <mutex>
#include <vector>

namespace {

constexpr double TWO_PI = 6.28318530717958647692;
constexpr int FFT_N = 1024;
constexpr int FFT_LOG2 = 10;
constexpr int USABLE_BINS = 800; // inner 800 of 1024 bins (~1.6 MHz at 2.048 MSPS)
constexpr int PANO_BINS = 1024;
constexpr uint32_t HOP_STEP_HZ = 1600000u;

} // namespace

struct PanoScannerContext {
    std::mutex mutex;
    PanoRetuneCallback retune_cb = nullptr;
    void *ud = nullptr;

    uint32_t start_freq_hz = 118000000;
    uint32_t end_freq_hz = 137000000;
    double sample_rate_hz = 2048000.0;
    float peak_threshold_db = -40.0f;

    std::vector<uint32_t> hop_centers;
    int hop_index = 0;
    uint32_t current_hop_hz = 118800000;
    bool awaiting_retune = false;
    int settle_chunks = 0;

    std::array<float, PANO_BINS> live_db{};
    std::array<float, PANO_BINS> sweep_acc{};
    std::array<bool, PANO_BINS> sweep_hit{};
    std::array<float, PANO_BINS> peak_db{};
    std::array<float, PANO_BINS> last_sweep_row{};
    bool sweep_row_ready = false;
    uint64_t sweeps_completed = 0;
    float noise_floor_db = -85.0f;

    // Detected peaks bucketed to ~25 kHz grid
    struct PeakRecord {
        uint32_t freq_hz = 0;
        float power_db = -100.0f;
        float peak_db = -100.0f;
        uint32_t hits = 0;
    };
    std::map<uint32_t, PeakRecord> peaks;

    FFTSetup fft = nullptr;
    std::array<float, FFT_N> hann{};

    PanoScannerContext() {
        fft = vDSP_create_fftsetup(FFT_LOG2, kFFTRadix2);
        for (int i = 0; i < FFT_N; ++i) {
            hann[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (FFT_N - 1))));
        }
        rebuild_hops();
    }

    ~PanoScannerContext() {
        if (fft) {
            vDSP_destroy_fftsetup(fft);
            fft = nullptr;
        }
    }

    void rebuild_hops() {
        if (end_freq_hz <= start_freq_hz) end_freq_hz = start_freq_hz + HOP_STEP_HZ;
        hop_centers.clear();
        uint64_t span = static_cast<uint64_t>(end_freq_hz - start_freq_hz);
        uint64_t step = static_cast<uint64_t>(HOP_STEP_HZ);
        if (span <= step) {
            hop_centers.push_back(start_freq_hz + static_cast<uint32_t>(span / 2));
        } else {
            for (uint64_t f = start_freq_hz + step / 2; f < end_freq_hz; f += step) {
                hop_centers.push_back(static_cast<uint32_t>(f));
            }
            if (hop_centers.empty() || hop_centers.back() + step / 2 < end_freq_hz) {
                uint32_t last_c = end_freq_hz > step / 2 ? (end_freq_hz - static_cast<uint32_t>(step / 2)) : start_freq_hz;
                hop_centers.push_back(last_c);
            }
        }
        hop_index = 0;
        current_hop_hz = hop_centers.front();
        awaiting_retune = false;
        settle_chunks = 1;
        reset_buffers();
    }

    void reset_buffers() {
        live_db.fill(-90.0f);
        sweep_acc.fill(-120.0f);
        sweep_hit.fill(false);
        peak_db.fill(-90.0f);
        last_sweep_row.fill(-90.0f);
        sweep_row_ready = false;
        sweeps_completed = 0;
        peaks.clear();
    }

    void finalize_sweep() {
        std::vector<float> vals;
        vals.reserve(PANO_BINS);
        for (int i = 0; i < PANO_BINS; ++i) {
            if (sweep_hit[static_cast<size_t>(i)]) {
                live_db[static_cast<size_t>(i)] = sweep_acc[static_cast<size_t>(i)];
            } else if (i > 0) {
                live_db[static_cast<size_t>(i)] = live_db[static_cast<size_t>(i - 1)];
            }
            last_sweep_row[static_cast<size_t>(i)] = live_db[static_cast<size_t>(i)];
            if (live_db[static_cast<size_t>(i)] > peak_db[static_cast<size_t>(i)]) {
                peak_db[static_cast<size_t>(i)] = live_db[static_cast<size_t>(i)];
            }
            vals.push_back(live_db[static_cast<size_t>(i)]);
        }
        if (!vals.empty()) {
            std::nth_element(vals.begin(), vals.begin() + vals.size() / 4, vals.end());
            noise_floor_db = vals[vals.size() / 4];
        }

        // Peak detection (local maxima above threshold)
        const double span = static_cast<double>(end_freq_hz - start_freq_hz);
        for (int i = 1; i < PANO_BINS - 1; ++i) {
            float v = live_db[static_cast<size_t>(i)];
            if (v >= peak_threshold_db &&
                v >= live_db[static_cast<size_t>(i - 1)] &&
                v >= live_db[static_cast<size_t>(i + 1)]) {
                double f = static_cast<double>(start_freq_hz) + span * (static_cast<double>(i) / (PANO_BINS - 1));
                uint32_t bucket = static_cast<uint32_t>(std::llround(f / 25000.0)) * 25000u;
                auto &rec = peaks[bucket];
                rec.freq_hz = static_cast<uint32_t>(std::llround(f));
                rec.power_db = v;
                if (v > rec.peak_db) rec.peak_db = v;
                rec.hits++;
            }
        }
        // Keep peak map bounded
        if (peaks.size() > 256) {
            auto min_it = peaks.begin();
            for (auto it = peaks.begin(); it != peaks.end(); ++it) {
                if (it->second.peak_db < min_it->second.peak_db) min_it = it;
            }
            peaks.erase(min_it);
        }

        sweep_acc.fill(-120.0f);
        sweep_hit.fill(false);
        sweep_row_ready = true;
        sweeps_completed++;
    }
};

extern "C" {

PanoScannerContext *pano_scanner_create(void) {
    return new PanoScannerContext();
}

void pano_scanner_destroy(PanoScannerContext *ctx) {
    delete ctx;
}

void pano_scanner_reset(PanoScannerContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->hop_index = 0;
    ctx->current_hop_hz = ctx->hop_centers.front();
    ctx->awaiting_retune = false;
    ctx->settle_chunks = 1;
    ctx->reset_buffers();
}

void pano_scanner_configure(
    PanoScannerContext *ctx,
    uint32_t start_freq_hz,
    uint32_t end_freq_hz,
    double sample_rate_hz,
    float peak_threshold_db
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->start_freq_hz = start_freq_hz;
    ctx->end_freq_hz = end_freq_hz;
    ctx->sample_rate_hz = sample_rate_hz > 100000.0 ? sample_rate_hz : 2048000.0;
    ctx->peak_threshold_db = peak_threshold_db;
    ctx->rebuild_hops();
}

void pano_scanner_set_retune_callback(PanoScannerContext *ctx, PanoRetuneCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->retune_cb = cb;
    ctx->ud = userdata;
}

void pano_scanner_confirm_retune(PanoScannerContext *ctx, uint32_t actual_center_hz) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->current_hop_hz = actual_center_hz;
    ctx->awaiting_retune = false;
    ctx->settle_chunks = 1; // discard 1 USB buffer after PLL settles
}

void pano_scanner_feed_iq_u8(PanoScannerContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < static_cast<size_t>(FFT_N * 2)) return;

    PanoRetuneCallback cb_to_call = nullptr;
    void *ud_to_call = nullptr;
    uint32_t next_hz = 0;

    {
        std::lock_guard<std::mutex> lock(ctx->mutex);
        if (ctx->awaiting_retune) return;
        if (ctx->settle_chunks > 0) {
            ctx->settle_chunks--;
            return;
        }

        const size_t n_samp = byte_len / 2;
        const int n_frames = std::min(2, static_cast<int>(n_samp / FFT_N));
        if (n_frames <= 0) return;

        std::array<float, FFT_N> re{}, im{}, pwr_avg{};
        pwr_avg.fill(0.0f);
        constexpr float SCALE = 1.0f / 127.5f;

        for (int f = 0; f < n_frames; ++f) {
            const uint8_t *p = iq + static_cast<size_t>(f * FFT_N) * 2u;
            for (int i = 0; i < FFT_N; ++i) {
                float w = ctx->hann[static_cast<size_t>(i)];
                re[static_cast<size_t>(i)] = (static_cast<float>(p[2 * i]) - 127.5f) * SCALE * w;
                im[static_cast<size_t>(i)] = (static_cast<float>(p[2 * i + 1]) - 127.5f) * SCALE * w;
            }
            DSPSplitComplex sp{re.data(), im.data()};
            vDSP_fft_zip(ctx->fft, &sp, 1, FFT_LOG2, FFT_FORWARD);
            constexpr int HALF = FFT_N / 2;
            for (int i = 0; i < FFT_N; ++i) {
                int src = (i + HALF) & (FFT_N - 1);
                float pr = (re[static_cast<size_t>(src)] * re[static_cast<size_t>(src)] +
                            im[static_cast<size_t>(src)] * im[static_cast<size_t>(src)]) / (FFT_N * FFT_N * 0.25f);
                pwr_avg[static_cast<size_t>(i)] += pr;
            }
        }
        // Interpolate DC spike bin
        pwr_avg[FFT_N / 2] = 0.5f * (pwr_avg[FFT_N / 2 - 1] + pwr_avg[FFT_N / 2 + 1]);

        const int start_bin = (FFT_N - USABLE_BINS) / 2;
        const double bin_hz = ctx->sample_rate_hz / static_cast<double>(FFT_N);
        const double span = static_cast<double>(ctx->end_freq_hz - ctx->start_freq_hz);

        for (int b = start_bin; b < start_bin + USABLE_BINS; ++b) {
            double f_hz = static_cast<double>(ctx->current_hop_hz) + (static_cast<double>(b) - FFT_N / 2) * bin_hz;
            if (f_hz < static_cast<double>(ctx->start_freq_hz) || f_hz > static_cast<double>(ctx->end_freq_hz)) {
                continue;
            }
            float p = pwr_avg[static_cast<size_t>(b)] / static_cast<float>(n_frames);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            int dst = std::clamp(static_cast<int>(std::llround((f_hz - ctx->start_freq_hz) / span * (PANO_BINS - 1))),
                                 0, PANO_BINS - 1);
            if (!ctx->sweep_hit[static_cast<size_t>(dst)] || db > ctx->sweep_acc[static_cast<size_t>(dst)]) {
                ctx->sweep_acc[static_cast<size_t>(dst)] = db;
                ctx->sweep_hit[static_cast<size_t>(dst)] = true;
            }
            if (db > ctx->live_db[static_cast<size_t>(dst)] || ctx->sweeps_completed == 0) {
                ctx->live_db[static_cast<size_t>(dst)] = db;
            }
            if (db > ctx->peak_db[static_cast<size_t>(dst)]) {
                ctx->peak_db[static_cast<size_t>(dst)] = db;
            }
        }

        // Advance to next hop
        ctx->hop_index++;
        if (ctx->hop_index >= static_cast<int>(ctx->hop_centers.size())) {
            ctx->hop_index = 0;
            ctx->finalize_sweep();
        }
        if (ctx->hop_centers.size() > 1) {
            next_hz = ctx->hop_centers[static_cast<size_t>(ctx->hop_index)];
            ctx->awaiting_retune = true;
            cb_to_call = ctx->retune_cb;
            ud_to_call = ctx->ud;
        }
    }

    if (cb_to_call) {
        cb_to_call(next_hz, ud_to_call);
    }
}

void pano_scanner_get_status(PanoScannerContext *ctx, PanoStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->start_freq_hz = ctx->start_freq_hz;
    out->end_freq_hz = ctx->end_freq_hz;
    out->current_hop_hz = ctx->current_hop_hz;
    out->hop_index = ctx->hop_index;
    out->total_hops = static_cast<int>(ctx->hop_centers.size());
    out->sweep_progress = out->total_hops > 0
        ? static_cast<float>(ctx->hop_index) / static_cast<float>(out->total_hops)
        : 0.0f;
    out->sweeps_completed = ctx->sweeps_completed;
    out->noise_floor_db = ctx->noise_floor_db;
}

void pano_scanner_get_bins(PanoScannerContext *ctx, float *out_live_db, float *out_peak_db, int bins) {
    if (!ctx || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (int i = 0; i < bins; ++i) {
        int src = (i * PANO_BINS) / bins;
        if (out_live_db) out_live_db[i] = ctx->live_db[static_cast<size_t>(src)];
        if (out_peak_db) out_peak_db[i] = ctx->peak_db[static_cast<size_t>(src)];
    }
}

bool pano_scanner_consume_sweep_row(PanoScannerContext *ctx, float *out_row_db, int bins) {
    if (!ctx || !out_row_db || bins <= 0) return false;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (!ctx->sweep_row_ready) return false;
    ctx->sweep_row_ready = false;
    for (int i = 0; i < bins; ++i) {
        int src = (i * PANO_BINS) / bins;
        out_row_db[i] = ctx->last_sweep_row[static_cast<size_t>(src)];
    }
    return true;
}

int pano_scanner_get_peaks(PanoScannerContext *ctx, PanoPeakC *out_peaks, int max_peaks) {
    if (!ctx || !out_peaks || max_peaks <= 0) return 0;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    std::vector<PanoPeakC> list;
    list.reserve(ctx->peaks.size());
    for (const auto &kv : ctx->peaks) {
        list.push_back({kv.second.freq_hz, kv.second.power_db, kv.second.peak_db, kv.second.hits});
    }
    std::sort(list.begin(), list.end(), [](const PanoPeakC &a, const PanoPeakC &b) {
        return a.peak_db > b.peak_db;
    });
    int n = std::min(max_peaks, static_cast<int>(list.size()));
    for (int i = 0; i < n; ++i) {
        out_peaks[i] = list[static_cast<size_t>(i)];
    }
    return n;
}

void pano_scanner_clear_peaks(PanoScannerContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->peaks.clear();
    ctx->peak_db.fill(-90.0f);
}

} // extern "C"
