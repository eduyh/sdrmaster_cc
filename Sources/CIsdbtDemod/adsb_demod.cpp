#include "include/adsb_demod.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

constexpr uint32_t MODES_GENERATOR = 0xFFF409u;
constexpr int LONG_BITS = 112;
constexpr int SHORT_BITS = 56;
constexpr int PREAMBLE_SAMPLES = 16; // 8 us at 2.0 MSPS
constexpr int MAX_MSG_SAMPLES = PREAMBLE_SAMPLES + LONG_BITS * 2; // 240
constexpr int SPEC_FFT = 256;
constexpr double TWO_PI = 6.28318530717958647692;

uint32_t modes_checksum(const uint8_t *msg, int bits) {
    uint32_t rem = 0;
    int data_bits = bits - 24;
    for (int i = 0; i < data_bits; ++i) {
        int bit = (msg[i / 8] >> (7 - (i % 8))) & 1;
        bool carry = ((rem & 0x800000u) != 0) ^ (bit != 0);
        rem = (rem << 1) & 0xFFFFFFu;
        if (carry) {
            rem ^= MODES_GENERATOR;
        }
    }
    int pb = data_bits / 8;
    uint32_t rx = (static_cast<uint32_t>(msg[pb]) << 16) |
                  (static_cast<uint32_t>(msg[pb + 1]) << 8) |
                  static_cast<uint32_t>(msg[pb + 2]);
    return rem ^ rx;
}

} // namespace

struct AdsbDemodContext {
    std::mutex mutex;
    AdsbFrameCallback cb = nullptr;
    void *ud = nullptr;

    std::array<float, 256 * 256> mag_lut{};
    std::array<uint32_t, LONG_BITS> synd_long{};
    std::vector<float> mag_buf;

    uint64_t preambles_detected = 0;
    uint64_t frames_valid = 0;
    uint64_t frames_fixed_1bit = 0;
    uint64_t crc_failures = 0;
    float signal_dbfs = -90.0f;
    float noise_floor_dbfs = -90.0f;

    FFTSetup spec_fft = nullptr;
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    size_t spec_sample_acc = 0;

    AdsbDemodContext() {
        for (int i = 0; i < 256; ++i) {
            float fi = static_cast<float>(i) - 127.5f;
            for (int q = 0; q < 256; ++q) {
                float fq = static_cast<float>(q) - 127.5f;
                mag_lut[static_cast<size_t>(i * 256 + q)] = std::hypot(fi, fq) / 127.5f;
            }
        }
        // Build 1-bit error syndrome table for 112-bit DF17/DF18 messages
        for (int bit = 0; bit < LONG_BITS; ++bit) {
            uint8_t tmp[14] = {};
            tmp[bit / 8] = static_cast<uint8_t>(1u << (7 - (bit % 8)));
            synd_long[static_cast<size_t>(bit)] = modes_checksum(tmp, LONG_BITS);
        }
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
    }

    ~AdsbDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void reset_stats() {
        mag_buf.clear();
        preambles_detected = 0;
        frames_valid = 0;
        frames_fixed_1bit = 0;
        crc_failures = 0;
        signal_dbfs = -90.0f;
        noise_floor_dbfs = -90.0f;
        spec_db.fill(-90.0f);
        spec_sample_acc = 0;
    }

    void update_spectrum_from_iq(const uint8_t *iq, size_t n_samples) {
        spec_sample_acc += n_samples;
        if (!spec_fft || n_samples < static_cast<size_t>(SPEC_FFT) || spec_sample_acc < 32768) {
            return;
        }
        spec_sample_acc = 0;
        constexpr float SCALE = 1.0f / 127.5f;
        const uint8_t *p = iq + (n_samples - static_cast<size_t>(SPEC_FFT)) * 2;
        for (int i = 0; i < SPEC_FFT; ++i) {
            float re = (static_cast<float>(p[2 * i]) - 127.5f) * SCALE;
            float im = (static_cast<float>(p[2 * i + 1]) - 127.5f) * SCALE;
            float w = spec_win[static_cast<size_t>(i)];
            fft_re[static_cast<size_t>(i)] = re * w;
            fft_im[static_cast<size_t>(i)] = im * w;
        }
        DSPSplitComplex sp{fft_re.data(), fft_im.data()};
        vDSP_fft_zip(spec_fft, &sp, 1, 8, FFT_FORWARD);
        constexpr int HALF = SPEC_FFT / 2;
        for (int i = 0; i < SPEC_FFT; ++i) {
            int src = (i + HALF) & (SPEC_FFT - 1);
            float re = fft_re[static_cast<size_t>(src)];
            float im = fft_im[static_cast<size_t>(src)];
            float pwr = (re * re + im * im) / (SPEC_FFT * SPEC_FFT * 0.25f);
            float db = 10.0f * std::log10(std::max(pwr, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.72f * spec_db[static_cast<size_t>(i)] + 0.28f * db;
        }
    }

    void process_buffer() {
        const size_t n = mag_buf.size();
        if (n < static_cast<size_t>(MAX_MSG_SAMPLES + 2)) return;

        // Track chunk noise floor using median-ish low average
        float pwr_sum = 0.0f;
        size_t stride = std::max<size_t>(1, n / 256);
        size_t cnt = 0;
        for (size_t i = 0; i < n; i += stride) {
            pwr_sum += mag_buf[i];
            cnt++;
        }
        float avg_mag = cnt > 0 ? (pwr_sum / static_cast<float>(cnt)) : 1e-4f;
        noise_floor_dbfs = 20.0f * std::log10(std::max(avg_mag, 1e-5f));

        const size_t limit = n - MAX_MSG_SAMPLES;
        size_t i = 0;
        while (i < limit) {
            const float *m = mag_buf.data() + i;
            // Mode-S preamble pulses at 0, 2, 7, 9; quiet at 1, 3, 4, 5, 6, 8, 10..15
            if (!(m[0] > m[1] && m[1] < m[2] && m[2] > m[3] &&
                  m[3] < m[0] && m[4] < m[0] && m[5] < m[0] && m[6] < m[0] &&
                  m[7] > m[8] && m[8] < m[9] && m[9] > m[6])) {
                ++i;
                continue;
            }

            float high = (m[0] + m[2] + m[7] + m[9]) * 0.25f;
            float low = (m[1] + m[3] + m[4] + m[5] + m[6] + m[8] +
                         m[10] + m[11] + m[12] + m[13] + m[14] + m[15]) / 12.0f;

            if (high < 0.04f || high < low * 1.9f) {
                ++i;
                continue;
            }

            // Ensure quiet gap samples are actually below threshold
            float gate = high * 0.65f;
            if (m[4] > gate || m[5] > gate || m[11] > gate || m[12] > gate || m[13] > gate || m[14] > gate) {
                ++i;
                continue;
            }

            preambles_detected++;

            // Decode up to 112 bits using PPM differential slicing (2 samples/bit)
            uint8_t msg[14] = {};
            float sig_acc = high;
            int sig_cnt = 1;
            int bits_to_decode = LONG_BITS;
            int df = 0;

            for (int b = 0; b < bits_to_decode; ++b) {
                float s0 = m[PREAMBLE_SAMPLES + b * 2];
                float s1 = m[PREAMBLE_SAMPLES + b * 2 + 1];
                if (s0 > s1) {
                    msg[b / 8] |= static_cast<uint8_t>(1u << (7 - (b % 8)));
                    sig_acc += s0;
                } else {
                    sig_acc += s1;
                }
                sig_cnt++;
                if (b == 4) {
                    df = (msg[0] >> 3) & 0x1F;
                    if (df == 17 || df == 18 || df == 19 || df == 20 || df == 21 || df == 22 || df == 24) {
                        bits_to_decode = LONG_BITS;
                    } else {
                        bits_to_decode = SHORT_BITS;
                    }
                }
            }

            // Only emit standard valid DF types (DF17/18/11/4/5/20/21)
            bool interesting_df = (df == 17 || df == 18 || df == 11 || df == 20 || df == 21 || df == 4 || df == 5);
            if (!interesting_df) {
                ++i;
                continue;
            }

            float msg_dbfs = 20.0f * std::log10(std::max(sig_acc / static_cast<float>(sig_cnt), 1e-5f));
            int bits_fixed = 0;
            bool ok = false;

            if (bits_to_decode == LONG_BITS && (df == 17 || df == 18)) {
                uint32_t crc = modes_checksum(msg, LONG_BITS);
                if (crc == 0) {
                    ok = true;
                } else {
                    // Attempt 1-bit error correction on DF17/DF18
                    for (int bit = 0; bit < LONG_BITS; ++bit) {
                        if (synd_long[static_cast<size_t>(bit)] == crc) {
                            msg[bit / 8] ^= static_cast<uint8_t>(1u << (7 - (bit % 8)));
                            bits_fixed = 1;
                            ok = true;
                            break;
                        }
                    }
                }
            } else if (bits_to_decode == SHORT_BITS && df == 11) {
                uint32_t crc = modes_checksum(msg, SHORT_BITS);
                // DF11 can have non-zero IID in lower 7 bits
                if ((crc & 0xFFFF80u) == 0) {
                    ok = (crc == 0);
                }
            }

            if (ok) {
                frames_valid++;
                if (bits_fixed > 0) frames_fixed_1bit++;
                signal_dbfs = msg_dbfs;
                if (cb) {
                    cb(msg, bits_to_decode / 8, msg_dbfs, bits_fixed, ud);
                }
                i += static_cast<size_t>(PREAMBLE_SAMPLES + bits_to_decode * 2);
            } else {
                if (df == 17 || df == 18) crc_failures++;
                ++i;
            }
        }

        // Retain trailing samples for frames spanning chunk boundary
        if (i < n) {
            size_t keep = std::min(n - i, static_cast<size_t>(MAX_MSG_SAMPLES));
            std::memmove(mag_buf.data(), mag_buf.data() + (n - keep), keep * sizeof(float));
            mag_buf.resize(keep);
        } else {
            mag_buf.clear();
        }
    }
};

extern "C" {

AdsbDemodContext *adsb_demod_create(void) {
    return new AdsbDemodContext();
}

void adsb_demod_destroy(AdsbDemodContext *ctx) {
    delete ctx;
}

void adsb_demod_reset(AdsbDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_stats();
}

void adsb_demod_set_callback(AdsbDemodContext *ctx, AdsbFrameCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void adsb_demod_feed_iq_u8(AdsbDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n = byte_len / 2;
    const size_t old_sz = ctx->mag_buf.size();
    ctx->mag_buf.resize(old_sz + n);
    for (size_t i = 0; i < n; ++i) {
        size_t idx = static_cast<size_t>(iq[2 * i]) * 256u + static_cast<size_t>(iq[2 * i + 1]);
        ctx->mag_buf[old_sz + i] = ctx->mag_lut[idx];
    }
    ctx->update_spectrum_from_iq(iq, n);
    ctx->process_buffer();
}

void adsb_demod_get_status(AdsbDemodContext *ctx, AdsbStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->preambles_detected = ctx->preambles_detected;
    out->frames_valid = ctx->frames_valid;
    out->frames_fixed_1bit = ctx->frames_fixed_1bit;
    out->crc_failures = ctx->crc_failures;
    out->signal_dbfs = ctx->signal_dbfs;
    out->noise_floor_dbfs = ctx->noise_floor_dbfs;
}

void adsb_demod_get_spectrum(AdsbDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (bins == SPEC_FFT) {
        std::memcpy(out_db, ctx->spec_db.data(), SPEC_FFT * sizeof(float));
        return;
    }
    for (int i = 0; i < bins; ++i) {
        int src = (i * SPEC_FFT) / bins;
        out_db[i] = ctx->spec_db[static_cast<size_t>(std::clamp(src, 0, SPEC_FFT - 1))];
    }
}

} // extern "C"
