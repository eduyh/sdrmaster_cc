#include "include/sonde_demod.h"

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
constexpr double INTERM_FS = 256000.0;
constexpr double AUDIO_FS = 48000.0;
constexpr int SPEC_FFT = 256;

// Standard Vaisala RS41 64-byte whitening mask (bytes 0..63 repeating)
constexpr uint8_t RS41_MASK[64] = {
    0x96, 0x83, 0x3E, 0x51, 0xB1, 0x49, 0x08, 0x98,
    0x32, 0x05, 0x59, 0x0E, 0xF9, 0x44, 0xC6, 0x26,
    0x21, 0x60, 0xC2, 0xEA, 0x79, 0x5D, 0x6D, 0xA1,
    0x54, 0x69, 0x47, 0x0C, 0xDC, 0xE8, 0x5C, 0xF1,
    0xF7, 0x76, 0x82, 0x7F, 0x07, 0x99, 0xA2, 0x2C,
    0x93, 0x7C, 0x30, 0x63, 0xF5, 0x10, 0x2E, 0x61,
    0xD0, 0xBC, 0xB4, 0xB6, 0x06, 0xAA, 0xF4, 0x23,
    0x78, 0x6E, 0x3B, 0xAE, 0xBF, 0x7B, 0x4C, 0xC1
};

// RS41 64-bit sync word in wire bit order (LSB-first per byte of 0x10B6CA11229612F8)
constexpr uint64_t RS41_SYNC = 0x086D53884469481FULL;
constexpr int RS41_FRAME_BYTES = 320;

uint16_t rs41_crc16(const uint8_t *data, int len) {
    uint16_t crc = 0xFFFFu;
    for (int i = 0; i < len; ++i) {
        crc ^= static_cast<uint16_t>(data[i]) << 8;
        for (int b = 0; b < 8; ++b) {
            if (crc & 0x8000u) crc = static_cast<uint16_t>((crc << 1) ^ 0x1021u);
            else crc <<= 1;
        }
    }
    return crc;
}

int32_t read_le_i32(const uint8_t *p) {
    uint32_t v = static_cast<uint32_t>(p[0]) |
                 (static_cast<uint32_t>(p[1]) << 8) |
                 (static_cast<uint32_t>(p[2]) << 16) |
                 (static_cast<uint32_t>(p[3]) << 24);
    return static_cast<int32_t>(v);
}

int16_t read_le_i16(const uint8_t *p) {
    uint16_t v = static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
    return static_cast<int16_t>(v);
}

uint16_t read_le_u16(const uint8_t *p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

void ecef_to_wgs84(double x, double y, double z, double &lat_deg, double &lon_deg, double &alt_m) {
    constexpr double a = 6378137.0;
    constexpr double f = 1.0 / 298.257223563;
    constexpr double b = a * (1.0 - f);
    constexpr double e2 = 2.0 * f - f * f;
    constexpr double ep2 = (a * a - b * b) / (b * b);

    double p = std::hypot(x, y);
    if (p < 1.0) {
        lat_deg = (z >= 0.0) ? 90.0 : -90.0;
        lon_deg = 0.0;
        alt_m = std::fabs(z) - b;
        return;
    }
    double th = std::atan2(a * z, b * p);
    double sin_th = std::sin(th), cos_th = std::cos(th);
    double lat = std::atan2(z + ep2 * b * sin_th * sin_th * sin_th,
                            p - e2 * a * cos_th * cos_th * cos_th);
    double lon = std::atan2(y, x);
    double sin_lat = std::sin(lat);
    double N = a / std::sqrt(1.0 - e2 * sin_lat * sin_lat);
    double alt = p / std::cos(lat) - N;
    lat_deg = lat * 180.0 / M_PI;
    lon_deg = lon * 180.0 / M_PI;
    alt_m = alt;
}

template <typename T>
class FirFilter {
public:
    void design_lowpass(int taps, double cutoff_hz, double fs) {
        taps_ = std::max(3, taps | 1);
        coeffs_.assign(taps_, 0.0f);
        hist_.assign(taps_, T{});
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
        std::fill(hist_.begin(), hist_.end(), T{});
        pos_ = 0;
    }

    inline void push(const T &x) {
        hist_[pos_] = x;
        if (++pos_ >= taps_) pos_ = 0;
    }

    inline T compute() const {
        T acc{};
        int idx = pos_ - 1;
        if (idx < 0) idx = taps_ - 1;
        for (int k = 0; k < taps_; ++k) {
            acc += hist_[idx] * coeffs_[k];
            if (--idx < 0) idx = taps_ - 1;
        }
        return acc;
    }

    inline T process(const T &x) {
        push(x);
        return compute();
    }

private:
    int taps_ = 0;
    std::vector<float> coeffs_;
    std::vector<T> hist_;
    int pos_ = 0;
};

} // namespace

struct SondeDemodContext {
    std::mutex mutex;
    double in_fs = 2048000.0;
    double if_hz = 250000.0;
    double nco_phase = 0.0;
    FirFilter<Complex> stage1_lpf;
    FirFilter<Complex> ch_lpf;
    FirFilter<float> rs41_lpf;
    FirFilter<float> ims_lpf;
    int decim = 0;

    Complex prev_iq{1.0f, 0.0f};
    double resample_pos = 0.0;
    double resample_step = INTERM_FS / AUDIO_FS;
    float prev_fm = 0.0f, cur_fm = 0.0f;

    // RS41 4800 bps (10.0 samples/bit @ 48 kHz)
    double rs_bit_phase = 0.0;
    float rs_prev_s = 0.0f;
    uint64_t rs_sr = 0;
    bool rs_in_frame = false;
    bool rs_invert = false;
    uint8_t rs_cur_byte = 0;
    int rs_bit_in_byte = 0;
    std::array<uint8_t, RS41_FRAME_BYTES> rs_buf{};
    int rs_len = 0;

    // Meisei iMS-100 2400 bps Manchester (20 samples/bit, 10 samples/half-bit @ 48 kHz)
    double ims_half_phase = 0.0;
    float ims_prev_s = 0.0f;
    uint32_t ims_sr = 0;
    bool ims_in_frame = false;
    int ims_half_wait = 0;
    int ims_prev_half = 0;
    uint8_t ims_cur_byte = 0;
    int ims_bit_in_byte = 0;
    std::array<uint8_t, 64> ims_buf{};
    int ims_len = 0;

    SondeReadingCallback cb = nullptr;
    void *ud = nullptr;

    uint64_t rs41_frames = 0;
    uint64_t ims100_frames = 0;
    float pwr_ema = 1e-6f;
    float sig_dbfs = -90.0f;
    float snr_db = 0.0f;

    FFTSetup spec_fft = nullptr;
    std::array<Complex, SPEC_FFT> spec_ring{};
    std::array<float, SPEC_FFT> spec_win{};
    std::array<float, SPEC_FFT> spec_db{};
    std::array<float, SPEC_FFT> fft_re{};
    std::array<float, SPEC_FFT> fft_im{};
    int spec_pos = 0;
    int spec_counter = 0;

    SondeDemodContext() {
        spec_fft = vDSP_create_fftsetup(8, kFFTRadix2);
        for (int i = 0; i < SPEC_FFT; ++i) {
            spec_win[static_cast<size_t>(i)] = static_cast<float>(0.5 * (1.0 - std::cos(TWO_PI * i / (SPEC_FFT - 1))));
        }
        spec_db.fill(-90.0f);
        configure(2048000.0, 250000.0);
    }

    ~SondeDemodContext() {
        if (spec_fft) {
            vDSP_destroy_fftsetup(spec_fft);
            spec_fft = nullptr;
        }
    }

    void configure(double fs, double offset_hz) {
        in_fs = fs > 100000.0 ? fs : 2048000.0;
        if_hz = offset_hz;
        stage1_lpf.design_lowpass(63, 25000.0, in_fs);
        ch_lpf.design_lowpass(47, 12000.0, INTERM_FS);
        rs41_lpf.design_lowpass(21, 3600.0, AUDIO_FS);
        ims_lpf.design_lowpass(21, 3000.0, AUDIO_FS);
        resample_step = INTERM_FS / AUDIO_FS;
        reset_state();
    }

    void reset_state() {
        nco_phase = 0.0;
        stage1_lpf.reset();
        ch_lpf.reset();
        rs41_lpf.reset();
        ims_lpf.reset();
        decim = 0;
        prev_iq = Complex(1.0f, 0.0f);
        resample_pos = 0.0;
        prev_fm = cur_fm = 0.0f;
        rs_bit_phase = 0.0;
        rs_prev_s = 0.0f;
        rs_sr = 0;
        rs_in_frame = false;
        rs_invert = false;
        rs_cur_byte = 0;
        rs_bit_in_byte = 0;
        rs_len = 0;
        ims_half_phase = 0.0;
        ims_prev_s = 0.0f;
        ims_sr = 0;
        ims_in_frame = false;
        ims_half_wait = 0;
        ims_prev_half = 0;
        ims_cur_byte = 0;
        ims_bit_in_byte = 0;
        ims_len = 0;
    }

    void parse_rs41_frame() {
        // De-whiten bytes 8..319 (frame header starts at byte 0 of unwhitened frame: sync is bytes 0..7)
        // Store 8 sync bytes + 312 payload bytes -> mask starts at byte 0 of the full 320-byte frame
        std::array<uint8_t, RS41_FRAME_BYTES> d{};
        for (int i = 0; i < RS41_FRAME_BYTES; ++i) {
            d[static_cast<size_t>(i)] = static_cast<uint8_t>(rs_buf[static_cast<size_t>(i)] ^ RS41_MASK[i & 63]);
        }

        // Subframes start at byte 57 (or scan from byte 50..62 for 0x79 status subframe)
        SondeReading rd{};
        rd.type = SONDE_TYPE_RS41;
        rd.snr_db = snr_db;
        bool parsed_any = false;

        int pos = 57;
        while (pos + 4 < RS41_FRAME_BYTES) {
            uint8_t sub_id = d[static_cast<size_t>(pos)];
            int sub_len = static_cast<int>(d[static_cast<size_t>(pos + 1)]);
            if (sub_id == 0x76 || sub_id == 0x00 || sub_len <= 0 || pos + 2 + sub_len + 2 > RS41_FRAME_BYTES) {
                if (sub_id == 0x76) break;
                pos++;
                continue;
            }
            uint16_t calc = rs41_crc16(d.data() + pos + 2, sub_len);
            uint16_t rx = read_le_u16(d.data() + pos + 2 + sub_len);
            if (calc == rx) {
                const uint8_t *p = d.data() + pos + 2;
                if (sub_id == 0x79 && sub_len >= 12) {
                    // Status subframe: frame# (u16 LE), serial (8 ASCII), battery (u8 * 0.1V)
                    rd.frame_num = read_le_u16(p);
                    char ser[9] = {};
                    std::memcpy(ser, p + 2, 8);
                    for (int k = 7; k >= 0; --k) {
                        if (ser[k] == ' ' || ser[k] == '\0') ser[k] = '\0';
                        else break;
                    }
                    std::strncpy(rd.serial, ser, sizeof(rd.serial) - 1);
                    rd.battery_v = static_cast<float>(p[10]) * 0.1f;
                    parsed_any = true;
                } else if (sub_id == 0x7B && sub_len >= 18) {
                    // GPS position subframe: ECEF X,Y,Z (i32 cm), Vx,Vy,Vz (i16 cm/s)
                    double x = static_cast<double>(read_le_i32(p)) * 0.01;
                    double y = static_cast<double>(read_le_i32(p + 4)) * 0.01;
                    double z = static_cast<double>(read_le_i32(p + 8)) * 0.01;
                    double r_mag = std::sqrt(x * x + y * y + z * z);
                    if (r_mag > 6000000.0 && r_mag < 6600000.0) {
                        ecef_to_wgs84(x, y, z, rd.latitude_deg, rd.longitude_deg, rd.altitude_m);
                        double vx = static_cast<double>(read_le_i16(p + 12)) * 0.01;
                        double vy = static_cast<double>(read_le_i16(p + 14)) * 0.01;
                        double vz = static_cast<double>(read_le_i16(p + 16)) * 0.01;
                        double lat_r = rd.latitude_deg * M_PI / 180.0;
                        double lon_r = rd.longitude_deg * M_PI / 180.0;
                        double climb = vx * std::cos(lat_r) * std::cos(lon_r) +
                                       vy * std::cos(lat_r) * std::sin(lon_r) +
                                       vz * std::sin(lat_r);
                        rd.climb_ms = climb;
                        rd.speed_ms = std::sqrt(std::max(0.0, vx * vx + vy * vy + vz * vz - climb * climb));
                        rd.has_gps = true;
                        parsed_any = true;
                    }
                }
            }
            pos += 2 + sub_len + 2;
        }

        if (parsed_any) {
            if (rd.serial[0] == '\0') std::strcpy(rd.serial, "RS41");
            rs41_frames++;
            if (cb) cb(&rd, ud);
        }
    }

    void feed_rs41_bit(int raw_bit) {
        if (!rs_in_frame) {
            rs_sr = (rs_sr << 1) | static_cast<uint64_t>(raw_bit & 1);
            int err_n = __builtin_popcountll(rs_sr ^ RS41_SYNC);
            int err_i = __builtin_popcountll((~rs_sr) ^ RS41_SYNC);
            if (err_n <= 4 || err_i <= 4) {
                rs_invert = (err_i < err_n);
                rs_in_frame = true;
                // Store 8 sync header bytes into rs_buf[0..7] so mask alignment starts at 0
                constexpr uint8_t sync_hdr[8] = {0x86, 0x35, 0xF4, 0x40, 0x93, 0xDF, 0x1A, 0x60};
                std::memcpy(rs_buf.data(), sync_hdr, 8);
                rs_len = 8;
                rs_cur_byte = 0;
                rs_bit_in_byte = 0;
            }
            return;
        }

        int bit = rs_invert ? (1 - (raw_bit & 1)) : (raw_bit & 1);
        // RS41 bytes are transmitted LSB-first on air
        rs_cur_byte = static_cast<uint8_t>((rs_cur_byte >> 1) | (bit ? 0x80u : 0x00u));
        if (++rs_bit_in_byte == 8) {
            rs_bit_in_byte = 0;
            rs_buf[static_cast<size_t>(rs_len++)] = rs_cur_byte;
            if (rs_len >= RS41_FRAME_BYTES) {
                parse_rs41_frame();
                rs_in_frame = false;
                rs_len = 0;
                rs_sr = 0;
            }
        }
    }

    void feed_ims_half_bit(int h) {
        if (!ims_in_frame) {
            ims_sr = (ims_sr << 1) | static_cast<uint32_t>(h & 1);
            // Common Meisei iMS-100 Manchester preamble/sync pattern
            if (__builtin_popcount((ims_sr & 0xFFFFu) ^ 0x96B5u) <= 1 ||
                __builtin_popcount((ims_sr & 0xFFFFu) ^ 0x694Au) <= 1) {
                ims_in_frame = true;
                ims_half_wait = 0;
                ims_cur_byte = 0;
                ims_bit_in_byte = 0;
                ims_len = 0;
            }
            return;
        }

        if (ims_half_wait == 0) {
            ims_prev_half = h & 1;
            ims_half_wait = 1;
        } else {
            ims_half_wait = 0;
            int bit = (ims_prev_half == 0 && (h & 1) == 1) ? 1 :
                      (ims_prev_half == 1 && (h & 1) == 0) ? 0 : -1;
            if (bit < 0) {
                ims_in_frame = false;
                return;
            }
            ims_cur_byte = static_cast<uint8_t>((ims_cur_byte << 1) | static_cast<uint8_t>(bit));
            if (++ims_bit_in_byte == 8) {
                ims_bit_in_byte = 0;
                if (ims_len < static_cast<int>(ims_buf.size())) {
                    ims_buf[static_cast<size_t>(ims_len++)] = ims_cur_byte;
                }
                if (ims_len >= 32) {
                    SondeReading rd{};
                    rd.type = SONDE_TYPE_IMS100;
                    std::snprintf(rd.serial, sizeof(rd.serial), "iMS-%02X%02X", ims_buf[0], ims_buf[1]);
                    rd.frame_num = read_le_u16(ims_buf.data() + 2);
                    rd.snr_db = snr_db;
                    ims100_frames++;
                    if (cb) cb(&rd, ud);
                    ims_in_frame = false;
                    ims_len = 0;
                }
            }
        }
    }

    void feed_fm_48k(float raw_fm) {
        // RS41 branch (4800 bps = 10.0 samples/bit)
        float s_rs = rs41_lpf.process(raw_fm);
        if ((rs_prev_s <= 0.0f && s_rs > 0.0f) || (rs_prev_s >= 0.0f && s_rs < 0.0f)) {
            if (rs_bit_phase < 0.5) rs_bit_phase *= 0.65;
            else rs_bit_phase += (1.0 - rs_bit_phase) * 0.35;
        }
        rs_prev_s = s_rs;
        double prev_rp = rs_bit_phase;
        rs_bit_phase += 4800.0 / AUDIO_FS;
        if (prev_rp < 0.5 && rs_bit_phase >= 0.5) {
            feed_rs41_bit(s_rs > 0.0f ? 1 : 0);
        }
        if (rs_bit_phase >= 1.0) rs_bit_phase -= 1.0;

        // Meisei iMS-100 branch (4800 half-bits/sec)
        float s_im = ims_lpf.process(raw_fm);
        if ((ims_prev_s <= 0.0f && s_im > 0.0f) || (ims_prev_s >= 0.0f && s_im < 0.0f)) {
            if (ims_half_phase < 0.5) ims_half_phase *= 0.65;
            else ims_half_phase += (1.0 - ims_half_phase) * 0.35;
        }
        ims_prev_s = s_im;
        double prev_ip = ims_half_phase;
        ims_half_phase += 4800.0 / AUDIO_FS;
        if (prev_ip < 0.5 && ims_half_phase >= 0.5) {
            feed_ims_half_bit(s_im > 0.0f ? 1 : 0);
        }
        if (ims_half_phase >= 1.0) ims_half_phase -= 1.0;
    }

    void update_spectrum() {
        for (int i = 0; i < SPEC_FFT; ++i) {
            int idx = (spec_pos + i) & (SPEC_FFT - 1);
            fft_re[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].real() * spec_win[static_cast<size_t>(i)];
            fft_im[static_cast<size_t>(i)] = spec_ring[static_cast<size_t>(idx)].imag() * spec_win[static_cast<size_t>(i)];
        }
        DSPSplitComplex sp{fft_re.data(), fft_im.data()};
        vDSP_fft_zip(spec_fft, &sp, 1, 8, FFT_FORWARD);
        constexpr int HALF = SPEC_FFT / 2;
        float noise = 0.0f, peak = -120.0f;
        for (int i = 0; i < SPEC_FFT; ++i) {
            int src = (i + HALF) & (SPEC_FFT - 1);
            float p = (fft_re[static_cast<size_t>(src)] * fft_re[static_cast<size_t>(src)] +
                       fft_im[static_cast<size_t>(src)] * fft_im[static_cast<size_t>(src)]) / (SPEC_FFT * SPEC_FFT);
            float db = 10.0f * std::log10(std::max(p, 1e-10f));
            spec_db[static_cast<size_t>(i)] = 0.72f * spec_db[static_cast<size_t>(i)] + 0.28f * db;
            if (spec_db[static_cast<size_t>(i)] > peak) peak = spec_db[static_cast<size_t>(i)];
            if (i < 48 || i >= SPEC_FFT - 48) noise += spec_db[static_cast<size_t>(i)];
        }
        snr_db = std::max(0.0f, peak - noise / 96.0f);
    }
};

extern "C" {

SondeDemodContext *sonde_demod_create(void) {
    return new SondeDemodContext();
}

void sonde_demod_destroy(SondeDemodContext *ctx) {
    delete ctx;
}

void sonde_demod_reset(SondeDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->reset_state();
    ctx->rs41_frames = 0;
    ctx->ims100_frames = 0;
}

void sonde_demod_configure(SondeDemodContext *ctx, double sample_rate_hz, double if_freq_hz) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->configure(sample_rate_hz, if_freq_hz);
}

void sonde_demod_set_callback(SondeDemodContext *ctx, SondeReadingCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->cb = cb;
    ctx->ud = userdata;
}

void sonde_demod_feed_iq_u8(SondeDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const size_t n = byte_len / 2;
    constexpr float SCALE = 1.0f / 127.5f;
    const double step = TWO_PI * (-ctx->if_hz) / ctx->in_fs;

    for (size_t i = 0; i < n; ++i) {
        Complex s((static_cast<float>(iq[2 * i]) - 127.5f) * SCALE,
                  (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE);
        ctx->nco_phase += step;
        if (ctx->nco_phase > M_PI) ctx->nco_phase -= TWO_PI;
        else if (ctx->nco_phase < -M_PI) ctx->nco_phase += TWO_PI;
        Complex rot(static_cast<float>(std::cos(ctx->nco_phase)), static_cast<float>(std::sin(ctx->nco_phase)));
        ctx->stage1_lpf.push(s * rot);
        if (++ctx->decim >= 8) {
            ctx->decim = 0;
            Complex raw = ctx->stage1_lpf.compute();
            ctx->spec_ring[static_cast<size_t>(ctx->spec_pos)] = raw;
            ctx->spec_pos = (ctx->spec_pos + 1) & (SPEC_FFT - 1);
            if (++ctx->spec_counter >= 10240) {
                ctx->spec_counter = 0;
                ctx->update_spectrum();
            }

            Complex dec = ctx->ch_lpf.process(raw);
            float p = std::norm(dec);
            ctx->pwr_ema += 0.004f * (p - ctx->pwr_ema);
            ctx->sig_dbfs = 10.0f * std::log10(std::max(ctx->pwr_ema, 1e-10f));

            Complex prod = dec * std::conj(ctx->prev_iq);
            ctx->prev_iq = dec;
            float angle = std::atan2(prod.imag(), prod.real());
            ctx->prev_fm = ctx->cur_fm;
            ctx->cur_fm = angle;
            while (ctx->resample_pos < 1.0) {
                float mu = static_cast<float>(ctx->resample_pos);
                ctx->feed_fm_48k(ctx->prev_fm + mu * (ctx->cur_fm - ctx->prev_fm));
                ctx->resample_pos += ctx->resample_step;
            }
            ctx->resample_pos -= 1.0;
        }
    }
}

void sonde_demod_feed_fm_audio_48k(SondeDemodContext *ctx, const float *samples, int count) {
    if (!ctx || !samples || count <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    for (int i = 0; i < count; ++i) {
        ctx->feed_fm_48k(samples[i]);
    }
}

void sonde_demod_get_status(SondeDemodContext *ctx, SondeStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->rs41_frames = ctx->rs41_frames;
    out->ims100_frames = ctx->ims100_frames;
    out->signal_dbfs = ctx->sig_dbfs;
    out->snr_db = ctx->snr_db;
}

void sonde_demod_get_spectrum(SondeDemodContext *ctx, float *out_db, int bins) {
    if (!ctx || !out_db || bins <= 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    int n = std::min(bins, SPEC_FFT);
    std::memcpy(out_db, ctx->spec_db.data(), static_cast<size_t>(n) * sizeof(float));
}

} // extern "C"
