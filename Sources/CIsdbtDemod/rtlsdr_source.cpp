#include "include/rtlsdr_source.h"
#include <rtl-sdr.h>

#include <atomic>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <thread>

namespace {

static bool contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle || !needle[0]) return false;
    size_t nlen = std::strlen(needle);
    for (const char *p = haystack; *p; ++p) {
        size_t i = 0;
        while (i < nlen && p[i] &&
               std::tolower(static_cast<unsigned char>(p[i])) == std::tolower(static_cast<unsigned char>(needle[i]))) {
            ++i;
        }
        if (i == nlen) return true;
    }
    return false;
}

static bool detect_blog_v4_strings(const char *mfg, const char *prod, const char *name) {
    if (contains_ci(prod, "Blog V4") || contains_ci(name, "Blog V4")) {
        return true;
    }
    bool is_blog = contains_ci(mfg, "RTLSDRBlog") || contains_ci(mfg, "Blog") ||
                   contains_ci(prod, "Blog") || contains_ci(name, "Blog");
    bool is_v4 = contains_ci(prod, "V4") || contains_ci(name, "V4");
    return is_blog && is_v4;
}

} // namespace

struct RtlSdrSource {
    rtlsdr_dev_t *dev = nullptr;
    std::atomic<bool> running{false};
    std::thread reader_thread;
    std::mutex mutex;
    RtlIqCallback cb = nullptr;
    void *userdata = nullptr;
    uint32_t tuned_freq_hz = 0;
    bool bias_tee_on = false;
    int direct_sampling_mode = 0;
    bool gain_auto = true;
    int manual_gain_tenth_db = 0;
    int effective_gain_tenth_db = -1;
    uint32_t sample_rate_hz = 2048000;

    static void async_callback(unsigned char *buf, uint32_t len, void *ctx) {
        auto *self = static_cast<RtlSdrSource *>(ctx);
        if (!self || !self->running.load(std::memory_order_relaxed)) return;
        if (self->cb && len > 0) {
            self->cb(buf, static_cast<size_t>(len), self->userdata);
        }
    }
};

extern "C" {

int rtlsdr_src_list_devices(RtlDeviceInfo *out_devices, int max_devices) {
    if (!out_devices || max_devices <= 0) return 0;
    uint32_t count = rtlsdr_get_device_count();
    int n = static_cast<int>(count) < max_devices ? static_cast<int>(count) : max_devices;
    for (int i = 0; i < n; ++i) {
        RtlDeviceInfo &info = out_devices[i];
        std::memset(&info, 0, sizeof(info));
        info.index = i;
        const char *name = rtlsdr_get_device_name(static_cast<uint32_t>(i));
        if (name) std::strncpy(info.name, name, sizeof(info.name) - 1);
        rtlsdr_get_device_usb_strings(
            static_cast<uint32_t>(i),
            info.manufacturer,
            info.product,
            info.serial
        );
        info.is_blog_v4 = detect_blog_v4_strings(info.manufacturer, info.product, info.name);
    }
    return n;
}

uint32_t rtlsdr_src_uhf_channel_freq_hz(int uhf_ch) {
    if (uhf_ch < 13 || uhf_ch > 52) return 0;
    return static_cast<uint32_t>(473142857ULL + 6000000ULL * static_cast<uint64_t>(uhf_ch - 13));
}

RtlSdrSource *rtlsdr_src_create(void) {
    return new RtlSdrSource();
}

void rtlsdr_src_destroy(RtlSdrSource *src) {
    if (!src) return;
    rtlsdr_src_close(src);
    delete src;
}

static int snap_tuner_gain(rtlsdr_dev_t *dev, int target_tenth_db) {
    int count = rtlsdr_get_tuner_gains(dev, nullptr);
    if (count <= 0) return target_tenth_db;
    int gains[128];
    int n = rtlsdr_get_tuner_gains(dev, gains);
    if (n <= 0) return target_tenth_db;
    int best = gains[0];
    int best_diff = std::abs(gains[0] - target_tenth_db);
    for (int i = 1; i < n && i < 128; ++i) {
        int diff = std::abs(gains[i] - target_tenth_db);
        if (diff < best_diff) {
            best_diff = diff;
            best = gains[i];
        }
    }
    return best;
}

static int apply_gain_locked(RtlSdrSource *src) {
    if (!src || !src->dev) return -1;
    if (src->gain_auto) {
        src->effective_gain_tenth_db = -1;
        return rtlsdr_set_tuner_gain_mode(src->dev, 0);
    }
    int r = rtlsdr_set_tuner_gain_mode(src->dev, 1);
    if (r < 0) return r;
    int snapped = snap_tuner_gain(src->dev, src->manual_gain_tenth_db);
    r = rtlsdr_set_tuner_gain(src->dev, snapped);
    if (r == 0) {
        src->effective_gain_tenth_db = snapped;
    }
    return r;
}

int rtlsdr_src_open(RtlSdrSource *src, int device_index) {
    if (!src) return -1;
    rtlsdr_src_close(src);

    std::lock_guard<std::mutex> lock(src->mutex);
    int r = rtlsdr_open(&src->dev, static_cast<uint32_t>(device_index));
    if (r < 0 || !src->dev) {
        src->dev = nullptr;
        return r < 0 ? r : -1;
    }

    src->direct_sampling_mode = 0;
    src->gain_auto = true;
    src->manual_gain_tenth_db = 0;
    src->effective_gain_tenth_db = -1;
    src->sample_rate_hz = 2048000;

    rtlsdr_set_sample_rate(src->dev, src->sample_rate_hz);
    apply_gain_locked(src);
    rtlsdr_set_agc_mode(src->dev, 0);
    rtlsdr_reset_buffer(src->dev);
    return 0;
}

void rtlsdr_src_close(RtlSdrSource *src) {
    if (!src) return;
    rtlsdr_src_stop(src);
    std::lock_guard<std::mutex> lock(src->mutex);
    if (src->dev) {
        if (src->bias_tee_on) {
            rtlsdr_set_bias_tee(src->dev, 0);
            src->bias_tee_on = false;
        }
        rtlsdr_close(src->dev);
        src->dev = nullptr;
    }
    src->tuned_freq_hz = 0;
    src->direct_sampling_mode = 0;
    src->gain_auto = true;
    src->manual_gain_tenth_db = 0;
    src->effective_gain_tenth_db = -1;
    src->sample_rate_hz = 2048000;
}

bool rtlsdr_src_is_open(RtlSdrSource *src) {
    if (!src) return false;
    std::lock_guard<std::mutex> lock(src->mutex);
    return src->dev != nullptr;
}

int rtlsdr_src_tune_channel(RtlSdrSource *src, int uhf_ch) {
    uint32_t ch_freq = rtlsdr_src_uhf_channel_freq_hz(uhf_ch);
    if (ch_freq == 0) return -1;
    // Tune -250 kHz below channel center so 1seg sits at +250 kHz IF (avoids zero-IF DC spike)
    return rtlsdr_src_tune_freq(src, ch_freq - 250000u);
}

int rtlsdr_src_tune_freq(RtlSdrSource *src, uint32_t center_freq_hz) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    int r = rtlsdr_set_center_freq(src->dev, center_freq_hz);
    if (r == 0) {
        src->tuned_freq_hz = center_freq_hz;
    }
    return r;
}

uint32_t rtlsdr_src_get_tuned_freq(RtlSdrSource *src) {
    if (!src) return 0;
    std::lock_guard<std::mutex> lock(src->mutex);
    return src->tuned_freq_hz;
}

int rtlsdr_src_set_gain_auto(RtlSdrSource *src, bool auto_gain) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    src->gain_auto = auto_gain;
    return apply_gain_locked(src);
}

int rtlsdr_src_set_gain_tenth_db(RtlSdrSource *src, int gain_tenth_db) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    src->gain_auto = false;
    src->manual_gain_tenth_db = gain_tenth_db;
    return apply_gain_locked(src);
}

int rtlsdr_src_get_effective_gain_tenth_db(RtlSdrSource *src) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev || src->gain_auto) return -1;
    return src->effective_gain_tenth_db;
}

int rtlsdr_src_get_gains(RtlSdrSource *src, int *out_gains_tenth_db, int max_gains) {
    if (!src || !out_gains_tenth_db || max_gains <= 0) return 0;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return 0;
    int count = rtlsdr_get_tuner_gains(src->dev, nullptr);
    if (count <= 0) return 0;
    if (count > max_gains) {
        int tmp[128];
        int actual = rtlsdr_get_tuner_gains(src->dev, tmp);
        int n = actual < max_gains ? actual : max_gains;
        for (int i = 0; i < n; ++i) out_gains_tenth_db[i] = tmp[i];
        return n;
    }
    return rtlsdr_get_tuner_gains(src->dev, out_gains_tenth_db);
}

int rtlsdr_src_set_ppm(RtlSdrSource *src, int ppm) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    return rtlsdr_set_freq_correction(src->dev, ppm);
}

int rtlsdr_src_get_tuner_type(RtlSdrSource *src) {
    if (!src) return 0;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return 0;
    return static_cast<int>(rtlsdr_get_tuner_type(src->dev));
}

bool rtlsdr_src_is_blog_v4(RtlSdrSource *src) {
    if (!src) return false;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return false;
    char mfg[256] = {};
    char prod[256] = {};
    char ser[256] = {};
    rtlsdr_get_usb_strings(src->dev, mfg, prod, ser);
    if (detect_blog_v4_strings(mfg, prod, "")) {
        return true;
    }
    return (rtlsdr_get_tuner_type(src->dev) == RTLSDR_TUNER_R828D) && contains_ci(mfg, "RTLSDRBlog");
}

int rtlsdr_src_set_bias_tee(RtlSdrSource *src, bool enabled) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    int r = rtlsdr_set_bias_tee(src->dev, enabled ? 1 : 0);
    if (r == 0) {
        src->bias_tee_on = enabled;
    }
    return r;
}

int rtlsdr_src_get_device_index_by_serial(const char *serial) {
    if (!serial || !serial[0]) return -1;
    return rtlsdr_get_index_by_serial(serial);
}

int rtlsdr_src_set_direct_sampling(RtlSdrSource *src, int mode) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    int target = (mode == 1 || mode == 2) ? mode : 0;
    if (target == src->direct_sampling_mode) {
        rtlsdr_set_agc_mode(src->dev, target != 0 ? 1 : 0);
        return 0;
    }
    int r = rtlsdr_set_direct_sampling(src->dev, target);
    if (r == 0) {
        src->direct_sampling_mode = target;
    }
    rtlsdr_set_agc_mode(src->dev, target != 0 ? 1 : 0);
    if (target == 0) {
        rtlsdr_set_sample_rate(src->dev, src->sample_rate_hz);
        apply_gain_locked(src);
    }
    return r;
}

int rtlsdr_src_set_sample_rate(RtlSdrSource *src, uint32_t rate_hz) {
    if (!src) return -1;
    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    src->sample_rate_hz = rate_hz;
    return rtlsdr_set_sample_rate(src->dev, rate_hz);
}

int rtlsdr_src_start(RtlSdrSource *src, RtlIqCallback cb, void *userdata) {
    if (!src) return -1;
    rtlsdr_src_stop(src);

    std::lock_guard<std::mutex> lock(src->mutex);
    if (!src->dev) return -1;
    src->cb = cb;
    src->userdata = userdata;
    rtlsdr_reset_buffer(src->dev);
    src->running.store(true);

    rtlsdr_dev_t *dev = src->dev;
    src->reader_thread = std::thread([src, dev]() {
        // 16384 * 8 = 131072 bytes (~32 ms per callback at 2.048 MSPS)
        rtlsdr_read_async(dev, RtlSdrSource::async_callback, src, 12, 131072);
        src->running.store(false);
    });
    return 0;
}

void rtlsdr_src_stop(RtlSdrSource *src) {
    if (!src) return;
    bool was_running = src->running.exchange(false);
    {
        std::lock_guard<std::mutex> lock(src->mutex);
        if (src->dev && was_running) {
            rtlsdr_cancel_async(src->dev);
        }
    }
    if (src->reader_thread.joinable()) {
        src->reader_thread.join();
    }
    src->cb = nullptr;
    src->userdata = nullptr;
}

bool rtlsdr_src_is_running(RtlSdrSource *src) {
    return src && src->running.load();
}

} // extern "C"
