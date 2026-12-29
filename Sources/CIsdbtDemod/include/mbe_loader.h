#ifndef MBE_LOADER_H
#define MBE_LOADER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Runtime optional loader for external libmbe (mbelib / mbelib-neo).
 * This project does NOT bundle mbelib source code or binaries.
 * Users may install libmbe.dylib separately for personal DV/C4FM voice synthesis.
 */
bool mbe_loader_is_available(void);
bool mbe_loader_reload(void);
void mbe_loader_get_info(char *path_out, size_t path_cap, char *version_out, size_t ver_cap);

#ifdef __cplusplus
}

namespace sdrmaster {

struct MbeSynthSession {
    alignas(16) uint8_t cur_mp[2048]{};
    alignas(16) uint8_t prev_mp[2048]{};
    alignas(16) uint8_t prev_mp_enhanced[2048]{};
    bool initialized = false;

    void reset();
    bool decode_dstar_72(const uint8_t bits72[72], float out160[160]);
    bool decode_ambe3600x2450_72(const uint8_t bits72[72], float out160[160]);
    bool decode_ambe2450_49(const char ambe_d[49], float out160[160]);
    bool decode_imbe_8x23(const char imbe_fr[8][23], float out160[160]);
};

} // namespace sdrmaster
#endif

#endif /* MBE_LOADER_H */
