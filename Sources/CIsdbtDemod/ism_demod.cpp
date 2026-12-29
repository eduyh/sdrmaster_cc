#include "include/ism_demod.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

using Complex = std::complex<float>;
constexpr double TWO_PI = 6.28318530717958647692;
constexpr double INTERM_FS = 256000.0; // 2048000 / 8
constexpr double US_PER_SAMP = 1e6 / INTERM_FS; // 3.90625 us/sample
constexpr int SPEC_FFT = 256;

class ComplexFir {
public:
    void design(int taps, double cutoff_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(taps_, 0.0f);
        hist_.assign(taps_, Complex(0.0f, 0.0f));
        pos_ = 0;
        double fc = std::clamp(cutoff_hz / fs, 0.001, 0.48);
        int mid = (taps_ - 1) / 2;
        double sum = 0.0;
        for (int i = 0; i < taps_; ++i) {
            double n = static_cast<double>(i - mid);
            double sinc = (n == 0.0) ? (2.0 * fc) : (std::sin(TWO_PI * fc * n) / (M_PI * n));
            double w = 0.42 - 0.5 * std::cos(TWO_PI * i / (taps_ - 1))
                            + 0.08 * std::cos(4.0 * M_PI * i / (taps_ - 1));
            coeffs_[i] = static_cast<float>(sinc * w);
            sum += coeffs_[i];
        }
        if (sum > 0.0) {
            for (float &c : coeffs_) c = static_cast<float>(c / sum);
        }
    }

    void reset() {
        std::fill(hist_.begin(), hist_.end(), Complex(0.0f, 0.0f));
        pos_ = 0;
    }

    inline void push(const Complex &x) {
        hist_[pos_] = x;
        if (++pos_ >= taps_) pos_ = 0;
    }

    inline Complex compute() const {
        Complex acc(0.0f, 0.0f);
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[idx] * coeffs_[k];
            if (--idx < 0) idx = taps_ - 1;
        }
        return acc;
    }

private:
    int taps_ = 0;
    std::vector<float> coeffs_;
    std::vector<Complex> hist_;
    int pos_ = 0;
};

struct PulsePair {
    float high_us;
    float low_us;
};

void bytes_to_hex(const std::vector<uint8_t> &bytes, char *out, size_t max_len) {
    size_t pos = 0;
    for (size_t i = 0; i < bytes.size() && pos + 3 < max_len; ++i) {
        pos += static_cast<size_t>(std::snprintf(out + pos, max_len - pos, "%02X", bytes[i]));
    }
    if (pos < max_len) out[pos] = '\0';
}

bool try_decode_nexus(const std::vector<PulsePair> &pulses, IsmEventC &ev) {
    // Nexus-TH / Rubicson: 36 bits PWM (high 300..750 us, 0-gap 750..1450 us, 1-gap 1500..2600 us)
    if (pulses.size() < 36) return false;
    uint64_t bits = 0;
    int bit_cnt = 0;
    for (const auto &p : pulses) {
        if (p.high_us >= 250.0f && p.high_us <= 800.0f) {
            if (p.low_us >= 700.0f && p.low_us <= 1450.0f) {
                bits = (bits << 1) | 0u;
                bit_cnt++;
            } else if (p.low_us >= 1500.0f && p.low_us <= 2700.0f) {
                bits = (bits << 1) | 1u;
                bit_cnt++;
            } else if (bit_cnt == 35 && p.low_us > 2700.0f) {
                // Final bit ends with sync gap; infer from previous length or skip
                break;
            } else if (bit_cnt > 0 && bit_cnt < 36) {
                bit_cnt = 0;
                bits = 0;
            }
        }
        if (bit_cnt == 36) break;
    }
    if (bit_cnt != 36) return false;

    uint8_t id = static_cast<uint8_t>((bits >> 28) & 0xFFu);
    int batt = static_cast<int>((bits >> 27) & 0x01u);
    int ch = static_cast<int>((bits >> 24) & 0x03u) + 1;
    int16_t temp_raw = static_cast<int16_t>((bits >> 12) & 0x0FFFu);
    if (temp_raw & 0x0800) temp_raw |= static_cast<int16_t>(0xF000);
    float temp_c = static_cast<float>(temp_raw) * 0.1f;
    uint8_t fixed = static_cast<uint8_t>((bits >> 8) & 0x0Fu);
    int hum = static_cast<int>(bits & 0xFFu);
    if (fixed != 0x0Fu || temp_c < -50.0f || temp_c > 70.0f || hum > 100) return false;

    std::strncpy(ev.protocol, "Nexus-TH", sizeof(ev.protocol) - 1);
    std::snprintf(ev.device_id, sizeof(ev.device_id), "%02X", id);
    ev.channel = ch;
    ev.has_temp = true;
    ev.temp_c = temp_c;
    ev.has_humidity = true;
    ev.humidity_pct = hum;
    ev.battery_ok = batt;
    std::snprintf(ev.state_text, sizeof(ev.state_text), "%.1f°C / %d%%", temp_c, hum);
    std::snprintf(ev.raw_hex, sizeof(ev.raw_hex), "%09llX", static_cast<unsigned long long>(bits & 0xFFFFFFFFFull));
    return true;
}

bool try_decode_prologue(const std::vector<PulsePair> &pulses, IsmEventC &ev) {
    if (pulses.size() < 36) return false;
    uint64_t bits = 0;
    int bit_cnt = 0;
    for (const auto &p : pulses) {
        if (p.high_us >= 300.0f && p.high_us <= 800.0f) {
            if (p.low_us >= 1500.0f && p.low_us <= 2600.0f) {
                bits = (bits << 1) | 0u;
                bit_cnt++;
            } else if (p.low_us >= 3300.0f && p.low_us <= 5000.0f) {
                bits = (bits << 1) | 1u;
                bit_cnt++;
            } else {
                bit_cnt = 0;
                bits = 0;
            }
        }
        if (bit_cnt == 36) break;
    }
    if (bit_cnt != 36) return false;
    uint8_t type = static_cast<uint8_t>((bits >> 32) & 0x0Fu);
    if (type != 5 && type != 9) return false;
    uint8_t id = static_cast<uint8_t>((bits >> 24) & 0xFFu);
    int batt = static_cast<int>((bits >> 23) & 0x01u);
    int ch = static_cast<int>((bits >> 20) & 0x03u) + 1;
    int16_t temp_raw = static_cast<int16_t>((bits >> 8) & 0x0FFFu);
    if (temp_raw & 0x0800) temp_raw |= static_cast<int16_t>(0xF000);
    float temp_c = static_cast<float>(temp_raw) * 0.1f;
    int hum = static_cast<int>(bits & 0xFFu);
    if (temp_c < -50.0f || temp_c > 70.0f || hum > 100) return false;

    std::strncpy(ev.protocol, "Prologue", sizeof(ev.protocol) - 1);
    std::snprintf(ev.device_id, sizeof(ev.device_id), "%02X", id);
    ev.channel = ch;
    ev.has_temp = true;
    ev.temp_c = temp_c;
    ev.has_humidity = (hum > 0 && hum <= 100);
    ev.humidity_pct = hum;
    ev.battery_ok = batt;
    if (ev.has_humidity) {
        std::snprintf(ev.state_text, sizeof(ev.state_text), "%.1f°C / %d%%", temp_c, hum);
    } else {
        std::snprintf(ev.state_text, sizeof(ev.state_text), "%.1f°C", temp_c);
    }
    std::snprintf(ev.raw_hex, sizeof(ev.raw_hex), "%09llX", static_cast<unsigned long long>(bits & 0xFFFFFFFFFull));
    return true;
}

bool try_decode_ev1527(const std::vector<PulsePair> &pulses, IsmEventC &ev) {
    // EV1527 / PT2262: 24 bits, each bit is short+long (0) or long+short (1), ratio ~1:3
    if (pulses.size() < 24) return false;
    uint32_t code = 0;
    int bit_cnt = 0;
    for (size_t i = 0; i < pulses.size() && bit_cnt < 24; ++i) {
        float h = pulses[i].high_us;
        float l = pulses[i].low_us;
        if (h < 120.0f || l < 120.0f || h > 3000.0f) {
            if (bit_cnt < 24) { bit_cnt = 0; code = 0; }
            continue;
        }
        // Final pulse of 24-bit frame often has a very long sync low (> 3500 us)
        if (bit_cnt == 23 && l > 3500.0f) {
            float avg_s = 0.0f;
            float avg_l = 0.0f;
            if (i > 0) {
                float pmin = std::min(pulses[i - 1].high_us, pulses[i - 1].low_us);
                float pmax = std::max(pulses[i - 1].high_us, pulses[i - 1].low_us);
                avg_s = pmin;
                avg_l = pmax;
                float mid = 0.5f * (avg_s + avg_l);
                code = (code << 1) | (h > mid ? 1u : 0u);
                bit_cnt++;
                break;
            }
        }
        if (l > 3200.0f) { bit_cnt = 0; code = 0; continue; }
        float ratio = (h > l) ? (h / l) : (l / h);
        if (ratio < 2.0f || ratio > 4.5f) {
            bit_cnt = 0;
            code = 0;
            continue;
        }
        code = (code << 1) | (h > l ? 1u : 0u);
        bit_cnt++;
    }
    if (bit_cnt != 24) return false;
    uint32_t addr = (code >> 4) & 0xFFFFFu;
    uint8_t btn = static_cast<uint8_t>(code & 0x0Fu);
    std::strncpy(ev.protocol, "EV1527/PT2262", sizeof(ev.protocol) - 1);
    std::snprintf(ev.device_id, sizeof(ev.device_id), "%05X", addr);
    ev.channel = 0;
    ev.battery_ok = -1;
    std::snprintf(ev.state_text, sizeof(ev.state_text), "ボタン/状態: 0x%X", btn);
    std::snprintf(ev.raw_hex, sizeof(ev.raw_hex), "%06X", code & 0xFFFFFFu);
    return true;
}

bool try_decode_oregon_v21(const std::vector<PulsePair> &pulses, IsmEventC &ev) {
    // Oregon Scientific v2.1 uses Manchester coding (~488 us half-bit)
    if (pulses.size() < 40) return false;
    int good_hb = 0;
    for (const auto &p : pulses) {
        if ((p.high_us >= 300.0f && p.high_us <= 1300.0f) &&
            (p.low_us >= 300.0f && p.low_us <= 1300.0f)) {
            good_hb++;
        }
    }
    if (good_hb < 32) return false;

    // Decode half-bit stream
    std::vector<uint8_t> hb;
    hb.reserve(pulses.size() * 3);
    for (const auto &p : pulses) {
        int nh = (p.high_us > 730.0f) ? 2 : 1;
        int nl = (p.low_us > 730.0f) ? 2 : 1;
        if (p.high_us > 1400.0f || p.low_us > 1400.0f) break;
        for (int i = 0; i < nh; ++i) hb.push_back(1);
        for (int i = 0; i < nl; ++i) hb.push_back(0);
    }
    if (hb.size() < 120) return false;

    // Oregon v2.1 double-encodes bits (4 half-bits per data bit), simplified sync hunt for '1010' nibbles
    std::vector<uint8_t> bytes;
    for (size_t i = 0; i + 16 < hb.size(); i += 16) {
        uint8_t b = 0;
        for (int k = 0; k < 8; ++k) {
            if (hb[i + k * 2] == 0 && hb[i + k * 2 + 1] == 1) b |= static_cast<uint8_t>(1u << k);
        }
        bytes.push_back(b);
        if (bytes.size() >= 10) break;
    }
    if (bytes.size() < 8) return false;
    // Check THGN132N/THGR122N-style header nibble marker
    if (!(bytes[0] == 0x1A || bytes[0] == 0xFA || bytes[0] == 0xEA)) return false;

    uint8_t id = bytes[2];
    int ch = (bytes[1] >> 4) & 0x07;
    if (ch == 0) ch = 1;
    std::strncpy(ev.protocol, "Oregon v2.1", sizeof(ev.protocol) - 1);
    std::snprintf(ev.device_id, sizeof(ev.device_id), "%02X", id);
    ev.channel = ch;
    ev.battery_ok = (bytes[3] & 0x04) ? 0 : 1;
    bytes_to_hex(bytes, ev.raw_hex, sizeof(ev.raw_hex));
    std::snprintf(ev.state_text, sizeof(ev.state_text), "Oregon センサー Ch%d", ch);
    return true;
}

void fill_ook_raw_fallback(const std::vector<PulsePair> &pulses, IsmEventC &ev) {
    // Cluster low gaps to extract best-effort raw bits
    std::vector<float> lows;
    lows.reserve(pulses.size());
    for (const auto &p : pulses) {
        if (p.low_us < 4000.0f) lows.push_back(p.low_us);
    }
    std::sort(lows.begin(), lows.end());
    float s_us = lows.empty() ? 0.0f : lows[lows.size() / 4];
    float l_us = lows.empty() ? 0.0f : lows[(lows.size() * 3) / 4];
    float thr = 0.5f * (s_us + l_us);

    std::vector<uint8_t> bytes;
    uint8_t cur = 0;
    int bc = 0;
    for (const auto &p : pulses) {
        if (p.low_us > 4000.0f) break;
        cur = static_cast<uint8_t>((cur << 1) | (p.low_us > thr ? 1u : 0u));
        if (++bc == 8) {
            bytes.push_back(cur);
            cur = 0;
            bc = 0;
            if (bytes.size() >= 16) break;
        }
    }
    if (bc > 0 && bytes.size() < 16) {
        bytes.push_back(static_cast<uint8_t>(cur << (8 - bc)));
    }
    std::strncpy(ev.protocol, "OOK-RAW", sizeof(ev.protocol) - 1);
    std::strncpy(ev.device_id, "-", sizeof(ev.device_id) - 1);
    ev.channel = 0;
    ev.battery_ok = -1;
    bytes_to_hex(bytes, ev.raw_hex, sizeof(ev.raw_hex));
    std::snprintf(ev.state_text, sizeof(ev.state_text), "%dパルス (%.0f/%.0fµs)",
                  static_cast<int>(pulses.size()), s_us, l_us);
}

} // namespace

struct IsmDemodContext {
    std::mutex mutex;
    IsmEventCallback cb = nullptr;
    void *ud = nullptr;

    double in_fs = 2048000.0;
    double if_offset_hz = 250000.0;
    uint32_t rf_freq_hz = 433920000;

    double nco_phase = 0.0;
    ComplexFir stage1_lpf;
    ComplexFir ch_lpf;
    int decim = 0;

    // Adaptive envelope slicer
    float floor_ema = 0.02f;
    float peak_ema = 0.15f;
    bool in_high = false;
    int high_samples = 0;
    int low_samples = 0;
    float burst_peak_pwr = 1e-6f;
    std::vector<PulsePair> burst;

    // Spectrum FFT
    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    int spec_pos = 0;
    int spec_acc = 0;
    float signal_dbfs = -90.0f;
    float snr_db = 0.0f;
    uint64_t bursts_detected = 0;
    uint64_t packets_decoded = 0;

    IsmDemodContext() {
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        configure(2048000.0, 250000.0, 433920000);
    }

    ~IsmDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(double fs, double offset_hz, uint32_t rf_hz) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        if_offset_hz = offset_hz;
        rf_freq_hz = rf_hz;
        stage1_lpf.design(47, 80000.0, in_fs);
        ch_lpf.design(31, 45000.0, INTERM_FS);
        reset_state();
    }

    void reset_state() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        ch_lpf.reset();
        decim = 0;
        floor_ema = 0.02f;
        peak_ema = 0.15f;
        in_high = false;
        high_samples = 0;
        low_samples = 0;
        burst_peak_pwr = 1e-6f;
        burst.clear();
        spec_pos = 0;
        spec_acc = 0;
    }

    void update_spectrum() {
        std::array<float, SPEC_FFT> re{}, im{};
        for (int i = 0; i < SPEC_FFT; ++i) {
            int idx = (spec_pos + i) & (SPEC_FFT - 1);
            re[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].real() * spec_win[static_cast<size_t>(i)];
            im[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].imag() * spec_win[static_cast<size_t>(i)];
        }
        DSPSplitComplex sp{re.data(), im.data()};
        vDSP_fft_zip(spec_fft, &sp, 1, 8, FFT_FORWARD);
        constexpr int HALF = SPEC_FFT / 2;
        float peak = -120.0f;
        float noise = 0.0f;
        for (int i = 0; i < SPEC_FFT; ++i) {
            int src = (i + HALF) & (SPEC_FFT - 1);
            float p = (re[static_cast<size_t>(src)] * re[static_cast<size_t>(src)] +
                       im[static_cast<size_t>(src)] * im[static_cast<size_t>(src)]) / (SPEC_FFT * SPEC_FFT * 0.25f);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.7f * spec_db[static_cast<size_t>(i)] + 0.3f * db;
            if (spec_db[static_cast<size_t>(i)] > peak) peak = spec_db[static_cast<size_t>(i)];
            if (i < 48 || i >= SPEC_FFT - 48) noise += spec_db[static_cast<size_t>(i)];
        }
        snr_db = std::max(0.0f, peak - noise / 96.0f);
    }

    void flush_burst() {
        if (burst.size() >= 12) {
            bursts_detected++;
            IsmEventC ev{};
            ev.battery_ok = -1;
            ev.pulse_count = static_cast<int>(burst.size());
            ev.rssi_dbfs = 10.0f * std::log10(std::max(burst_peak_pwr, 1e-10f));
            ev.freq_hz = rf_freq_hz;

            bool decoded = try_decode_nexus(burst, ev) ||
                           try_decode_prologue(burst, ev) ||
                           try_decode_ev1527(burst, ev) ||
                           try_decode_oregon_v21(burst, ev);
            if (!decoded) {
                fill_ook_raw_fallback(burst, ev);
            } else {
                packets_decoded++;
            }
            if (cb) cb(&ev, ud);
        }
        burst.clear();
        burst_peak_pwr = 1e-6f;
    }

    void process_256k(const Complex &dec1) {
        spec_ring[static_cast<size_t>(spec_pos)] = dec1;
        spec_pos = (spec_pos + 1) & (SPEC_FFT - 1);
        if (++spec_acc >= 10240) {
            spec_acc = 0;
            update_spectrum();
        }

        ch_lpf.push(dec1);
        Complex z = ch_lpf.compute();
        float pwr = std::norm(z);
        float env = std::sqrt(pwr);
        float dbfs = 10.0f * std::log10(std::max(pwr, 1e-10f));
        signal_dbfs = 0.999f * signal_dbfs + 0.001f * dbfs;

        // Track adaptive floor (fast down, slow up) and envelope peak
        if (env < floor_ema) floor_ema += 0.02f * (env - floor_ema);
        else floor_ema += 0.0002f * (env - floor_ema);
        if (env > peak_ema) peak_ema += 0.08f * (env - peak_ema);
        else peak_ema += 0.0005f * (env - peak_ema);

        float span = std::max(0.06f, peak_ema - floor_ema);
        float on_thr = floor_ema + std::max(0.08f, 0.38f * span);
        float off_thr = floor_ema + std::max(0.04f, 0.18f * span);

        if (!in_high) {
            low_samples++;
            if (env >= on_thr) {
                if (high_samples > 0 && low_samples > 0) {
                    burst.push_back({
                        static_cast<float>(high_samples * US_PER_SAMP),
                        static_cast<float>(low_samples * US_PER_SAMP)
                    });
                    if (burst.size() > 256) flush_burst();
                }
                in_high = true;
                high_samples = 1;
                low_samples = 0;
                if (pwr > burst_peak_pwr) burst_peak_pwr = pwr;
            } else if (!burst.empty() && (low_samples * US_PER_SAMP) > 5500.0) {
                burst.push_back({
                    static_cast<float>(high_samples * US_PER_SAMP),
                    static_cast<float>(low_samples * US_PER_SAMP)
                });
                flush_burst();
                high_samples = 0;
            }
        } else {
            high_samples++;
            if (pwr > burst_peak_pwr) burst_peak_pwr = pwr;
            if (env <= off_thr) {
                in_high = false;
                low_samples = 1;
            }
        }
    }
};

extern "C" {

IsmDemodContext *ism_demod_create(void) {
    return new IsmDemodContext();
}

void ism_demod_destroy(IsmDemodContext *ctx) {
    delete ctx;
}

void ism_demod_reset(IsmDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
    ctx->bursts_detected = 0;
    ctx->packets_decoded = 0;
}

void ism_demod_configure(
    IsmDemodContext *ctx,
    double sample_rate_hz,
    double if_offset_hz,
    uint32_t rf_freq_hz
) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, if_offset_hz, rf_freq_hz);
}

void ism_demod_set_callback(IsmDemodContext *ctx, IsmEventCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void ism_demod_feed_iq_u8(IsmDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n = byte_len / 2;
    constexpr float SCALE = 1.0f / 127.5f;
    const double step = TWO_PI * (-ctx->if_offset_hz) / ctx->in_fs;

    for (size_t i = 0; i < n; ++i) {
        Complex s((static_cast<float>(iq[2 * i]) - 127.5f) * SCALE,
                  (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE);
        ctx->nco_phase += step;
        if (ctx->nco_phase > M_PI) ctx->nco_phase -= TWO_PI;
        else if (ctx->nco_phase < -M_PI) ctx->nco_phase += TWO_PI;
        Complex rot(static_cast<float>(std::cos(ctx->nco_phase)),
                    static_cast<float>(std::sin(ctx->nco_phase)));
        ctx->stage1_lpf.push(s * rot);
        if (++ctx->decim >= 8) {
            ctx->decim = 0;
            ctx->process_256k(ctx->stage1_lpf.compute());
        }
    }
}

void ism_demod_get_status(IsmDemodContext *ctx, IsmStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->signal_dbfs = ctx->signal_dbfs;
    out->snr_db = ctx->snr_db;
    out->bursts_detected = ctx->bursts_detected;
    out->packets_decoded = ctx->packets_decoded;
}

void ism_demod_get_spectrum(IsmDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int n = std::min(bins, SPEC_FFT);
    std::memcpy(out_db, ctx->spec_db.data(), static_cast<size_t>(n) * sizeof(float));
}

} // extern "C"
