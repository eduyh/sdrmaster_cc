#include "include/mbe_loader.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <mutex>
#include <string>
#include <vector>

namespace {

using MbeInitParmsFn = void (*)(void *, void *, void *);
using MbeProcessAmbe3600x2400FramefFn = void (*)(
    float *aout_buf,
    int *errs,
    int *errs2,
    char *err_str,
    char ambe_fr[4][24],
    char ambe_d[49],
    void *cur_mp,
    void *prev_mp,
    void *prev_mp_enhanced,
    int uvquality
);
using MbeProcessAmbe2450DatafFn = void (*)(
    float *aout_buf,
    int *errs,
    int *errs2,
    char *err_str,
    char ambe_d[49],
    void *cur_mp,
    void *prev_mp,
    void *prev_mp_enhanced,
    int uvquality
);
using MbeProcessImbe7200x4400FramefFn = void (*)(
    float *aout_buf,
    int *errs,
    int *errs2,
    char *err_str,
    char imbe_fr[8][23],
    char imbe_d[88],
    void *cur_mp,
    void *prev_mp,
    void *prev_mp_enhanced,
    int uvquality
);
using MbePrintVersionFn = void (*)(char *str);

struct MbeRuntime {
    std::mutex mutex;
    bool probed = false;
    bool available = false;
    void *handle = nullptr;
    std::string loaded_path;
    std::string version_str;

    MbeInitParmsFn init_parms = nullptr;
    MbeProcessAmbe3600x2400FramefFn process_dstar = nullptr;
    MbeProcessAmbe3600x2400FramefFn process_ambe3600x2450 = nullptr;
    MbeProcessAmbe2450DatafFn process_ambe2450 = nullptr;
    MbeProcessImbe7200x4400FramefFn process_imbe = nullptr;
    MbePrintVersionFn print_version = nullptr;

    void unload_locked() {
        if (handle) {
            dlclose(handle);
            handle = nullptr;
        }
        available = false;
        loaded_path.clear();
        version_str.clear();
        init_parms = nullptr;
        process_dstar = nullptr;
        process_ambe3600x2450 = nullptr;
        process_ambe2450 = nullptr;
        process_imbe = nullptr;
        print_version = nullptr;
    }

    std::vector<std::string> candidate_paths() const {
        std::vector<std::string> out;
        if (const char *env_path = std::getenv("SDRMASTER_MBELIB_PATH")) {
            if (env_path[0] != '\0') out.emplace_back(env_path);
        }
        if (const char *home = std::getenv("HOME")) {
            if (home[0] != '\0') {
                out.emplace_back(std::string(home) + "/Library/Application Support/SDR-Master/lib/libmbe.dylib");
            }
        }
        out.emplace_back("/opt/homebrew/lib/libmbe.dylib");
        out.emplace_back("/opt/homebrew/opt/mbelib/lib/libmbe.dylib");
        out.emplace_back("/usr/local/lib/libmbe.dylib");
        out.emplace_back("libmbe.dylib");
        return out;
    }

    bool load_locked() {
        unload_locked();
        probed = true;

        for (const std::string &path : candidate_paths()) {
            void *h = dlopen(path.c_str(), RTLD_LAZY | RTLD_LOCAL);
            if (!h) continue;

            auto fn_init = reinterpret_cast<MbeInitParmsFn>(dlsym(h, "mbe_initMbeParms"));
            auto fn_dstar = reinterpret_cast<MbeProcessAmbe3600x2400FramefFn>(dlsym(h, "mbe_processAmbe3600x2400Framef"));
            auto fn_ambe3600x2450 = reinterpret_cast<MbeProcessAmbe3600x2400FramefFn>(dlsym(h, "mbe_processAmbe3600x2450Framef"));
            auto fn_ambe2450 = reinterpret_cast<MbeProcessAmbe2450DatafFn>(dlsym(h, "mbe_processAmbe2450Dataf"));
            if (!fn_init || (!fn_dstar && !fn_ambe2450 && !fn_ambe3600x2450)) {
                dlclose(h);
                continue;
            }

            handle = h;
            init_parms = fn_init;
            process_dstar = fn_dstar;
            process_ambe3600x2450 = fn_ambe3600x2450;
            process_ambe2450 = fn_ambe2450;
            process_imbe = reinterpret_cast<MbeProcessImbe7200x4400FramefFn>(dlsym(h, "mbe_processImbe7200x4400Framef"));
            print_version = reinterpret_cast<MbePrintVersionFn>(dlsym(h, "mbe_printVersion"));
            loaded_path = path;
            if (print_version) {
                char ver[128]{};
                print_version(ver);
                ver[sizeof(ver) - 1] = '\0';
                version_str = ver;
            } else {
                version_str = "unknown";
            }
            available = true;
            return true;
        }
        return false;
    }

    bool ensure_loaded_locked() {
        if (!probed) {
            load_locked();
        }
        return available;
    }
};

MbeRuntime &runtime() {
    static MbeRuntime rt;
    return rt;
}

// D-STAR AMBE-2020 72-bit (6 x 12) de-interleave mapping into ambe_fr[4][24]
// Standard DSD/MMDVM mapping: w = block (0..3), x = bit index inside block (MSB first)
constexpr int DSTAR_DW[72] = {
    0, 0, 3, 2, 1, 1, 0, 0, 1, 1, 0, 0,
    2, 3, 1, 1, 2, 3, 1, 1, 0, 0, 2, 3,
    0, 0, 2, 3, 1, 1, 0, 0, 1, 1, 0, 0,
    2, 3, 1, 1, 2, 3, 1, 1, 0, 0, 2, 3,
    0, 0, 2, 3, 1, 1, 0, 0, 1, 1, 0, 0,
    2, 3, 1, 1, 2, 3, 1, 1, 0, 0, 2, 3
};

constexpr int DSTAR_DX[72] = {
    23, 22, 10, 10, 22, 21, 21, 20, 20, 19, 19, 18,
    9,  9,  18, 17, 8,  8,  17, 16, 17, 16, 7,  7,
    15, 14, 6,  6,  15, 14, 13, 12, 13, 12, 11, 10,
    5,  5,  11, 10, 4,  4,  9,  8,  9,  8,  3,  3,
    7,  6,  2,  2,  7,  6,  5,  4,  5,  4,  3,  2,
    1,  1,  3,  2,  0,  0,  1,  0,  1,  0,  0,  0
};

// Standard DVSI / NXDN / DCR AMBE+2 3600x2450 36-dibit (72-bit) de-interleave mapping
// Maps dibit i = 0..35 (bits[2*i], bits[2*i+1]) into ambe_fr[4][24]
// Coverage: [0][0..23]=24, [1][0..22]=23, [2][0..10]=11, [3][0..13]=14 (total 72 unique bits)
constexpr int AMBE3600X2450_RW[36] = {
    0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
    0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 2,
    0, 2, 0, 2, 0, 2, 0, 2, 0, 2, 0, 2
};
constexpr int AMBE3600X2450_RX[36] = {
    23, 10, 22, 9, 21, 8, 20, 7, 19, 6, 18, 5,
    17, 4, 16, 3, 15, 2, 14, 1, 13, 0, 12, 10,
    11, 9, 10, 8, 9, 7, 8, 6, 7, 5, 6, 4
};
constexpr int AMBE3600X2450_RY[36] = {
    0, 2, 0, 2, 0, 2, 0, 2, 0, 3, 0, 3,
    1, 3, 1, 3, 1, 3, 1, 3, 1, 3, 1, 3,
    1, 3, 1, 3, 1, 3, 1, 3, 1, 3, 1, 3
};
constexpr int AMBE3600X2450_RZ[36] = {
    5, 3, 4, 2, 3, 1, 2, 0, 1, 13, 0, 12,
    22, 11, 21, 10, 20, 9, 19, 8, 18, 7, 17, 6,
    16, 5, 15, 4, 14, 3, 13, 2, 12, 1, 11, 0
};

} // namespace

extern "C" bool mbe_loader_is_available(void) {
    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    return rt.ensure_loaded_locked();
}

extern "C" bool mbe_loader_reload(void) {
    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    return rt.load_locked();
}

extern "C" void mbe_loader_get_info(char *path_out, size_t path_cap, char *version_out, size_t ver_cap) {
    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    rt.ensure_loaded_locked();
    if (path_out && path_cap > 0) {
        std::strncpy(path_out, rt.loaded_path.c_str(), path_cap - 1);
        path_out[path_cap - 1] = '\0';
    }
    if (version_out && ver_cap > 0) {
        std::strncpy(version_out, rt.version_str.c_str(), ver_cap - 1);
        version_out[ver_cap - 1] = '\0';
    }
}

namespace sdrmaster {

void MbeSynthSession::reset() {
    std::memset(cur_mp, 0, sizeof(cur_mp));
    std::memset(prev_mp, 0, sizeof(prev_mp));
    std::memset(prev_mp_enhanced, 0, sizeof(prev_mp_enhanced));
    initialized = false;

    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    if (rt.ensure_loaded_locked() && rt.init_parms) {
        rt.init_parms(cur_mp, prev_mp, prev_mp_enhanced);
        initialized = true;
    }
}

bool MbeSynthSession::decode_dstar_72(const uint8_t bits72[72], float out160[160]) {
    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    if (!rt.ensure_loaded_locked() || !rt.process_dstar || !rt.init_parms) return false;
    if (!initialized) {
        std::memset(cur_mp, 0, sizeof(cur_mp));
        std::memset(prev_mp, 0, sizeof(prev_mp));
        std::memset(prev_mp_enhanced, 0, sizeof(prev_mp_enhanced));
        rt.init_parms(cur_mp, prev_mp, prev_mp_enhanced);
        initialized = true;
    }

    char ambe_fr[4][24]{};
    // Map 72 LSB-first D-STAR voice bits (6 x 12) into ambe_fr[4][24]
    for (int i = 0; i < 72; ++i) {
        int w = DSTAR_DW[i];
        int x = DSTAR_DX[i];
        if (w >= 0 && w < 4 && x >= 0 && x < 24) {
            ambe_fr[w][x] = bits72[i] ? 1 : 0;
        }
    }

    char ambe_d[49]{};
    int errs = 0;
    int errs2 = 0;
    char err_str[64]{};
    std::memset(out160, 0, sizeof(float) * 160);
    rt.process_dstar(out160, &errs, &errs2, err_str, ambe_fr, ambe_d,
                     cur_mp, prev_mp, prev_mp_enhanced, 3);
    // mbelib outputs float PCM scaled around [-32768, 32767]
    for (int i = 0; i < 160; ++i) {
        float s = out160[i];
        if (std::fabs(s) > 1.5f) s *= (1.0f / 32768.0f);
        out160[i] = std::clamp(s, -1.0f, 1.0f);
    }
    return true;
}

bool MbeSynthSession::decode_ambe3600x2450_72(const uint8_t bits72[72], float out160[160]) {
    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    if (!rt.ensure_loaded_locked() || !rt.process_ambe3600x2450 || !rt.init_parms) return false;
    if (!initialized) {
        std::memset(cur_mp, 0, sizeof(cur_mp));
        std::memset(prev_mp, 0, sizeof(prev_mp));
        std::memset(prev_mp_enhanced, 0, sizeof(prev_mp_enhanced));
        rt.init_parms(cur_mp, prev_mp, prev_mp_enhanced);
        initialized = true;
    }

    char ambe_fr[4][24]{};
    for (int i = 0; i < 36; ++i) {
        const uint8_t b0 = bits72[2 * i] ? 1 : 0;
        const uint8_t b1 = bits72[2 * i + 1] ? 1 : 0;
        ambe_fr[AMBE3600X2450_RW[i]][AMBE3600X2450_RX[i]] = static_cast<char>(b0);
        ambe_fr[AMBE3600X2450_RY[i]][AMBE3600X2450_RZ[i]] = static_cast<char>(b1);
    }

    char ambe_d[49]{};
    int errs = 0;
    int errs2 = 0;
    char err_str[64]{};
    std::memset(out160, 0, sizeof(float) * 160);
    rt.process_ambe3600x2450(out160, &errs, &errs2, err_str, ambe_fr, ambe_d,
                             cur_mp, prev_mp, prev_mp_enhanced, 3);
    for (int i = 0; i < 160; ++i) {
        float s = out160[i];
        if (std::fabs(s) > 1.5f) s *= (1.0f / 32768.0f);
        out160[i] = std::clamp(s, -1.0f, 1.0f);
    }
    return true;
}

bool MbeSynthSession::decode_ambe2450_49(const char ambe_d[49], float out160[160]) {
    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    if (!rt.ensure_loaded_locked() || !rt.process_ambe2450 || !rt.init_parms) return false;
    if (!initialized) {
        std::memset(cur_mp, 0, sizeof(cur_mp));
        std::memset(prev_mp, 0, sizeof(prev_mp));
        std::memset(prev_mp_enhanced, 0, sizeof(prev_mp_enhanced));
        rt.init_parms(cur_mp, prev_mp, prev_mp_enhanced);
        initialized = true;
    }

    char dcopy[49];
    std::memcpy(dcopy, ambe_d, 49);
    int errs = 0;
    int errs2 = 0;
    char err_str[64]{};
    std::memset(out160, 0, sizeof(float) * 160);
    rt.process_ambe2450(out160, &errs, &errs2, err_str, dcopy,
                        cur_mp, prev_mp, prev_mp_enhanced, 3);
    for (int i = 0; i < 160; ++i) {
        float s = out160[i];
        if (std::fabs(s) > 1.5f) s *= (1.0f / 32768.0f);
        out160[i] = std::clamp(s, -1.0f, 1.0f);
    }
    return true;
}

bool MbeSynthSession::decode_imbe_8x23(const char imbe_fr[8][23], float out160[160]) {
    MbeRuntime &rt = runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    if (!rt.ensure_loaded_locked() || !rt.process_imbe || !rt.init_parms) return false;
    if (!initialized) {
        std::memset(cur_mp, 0, sizeof(cur_mp));
        std::memset(prev_mp, 0, sizeof(prev_mp));
        std::memset(prev_mp_enhanced, 0, sizeof(prev_mp_enhanced));
        rt.init_parms(cur_mp, prev_mp, prev_mp_enhanced);
        initialized = true;
    }

    char fcopy[8][23];
    std::memcpy(fcopy, imbe_fr, sizeof(fcopy));
    char imbe_d[88]{};
    int errs = 0;
    int errs2 = 0;
    char err_str[64]{};
    std::memset(out160, 0, sizeof(float) * 160);
    rt.process_imbe(out160, &errs, &errs2, err_str, fcopy, imbe_d,
                    cur_mp, prev_mp, prev_mp_enhanced, 3);
    for (int i = 0; i < 160; ++i) {
        float s = out160[i];
        if (std::fabs(s) > 1.5f) s *= (1.0f / 32768.0f);
        out160[i] = std::clamp(s, -1.0f, 1.0f);
    }
    return true;
}

} // namespace sdrmaster
