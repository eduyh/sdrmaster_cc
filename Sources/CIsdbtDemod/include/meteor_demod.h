#ifndef METEOR_DEMOD_H
#define METEOR_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MeteorDemodContext MeteorDemodContext;

typedef struct {
    bool pll_locked;
    bool sync_locked;
    uint64_t cadu_count;
    uint64_t rs_ok;
    uint64_t rs_err;
    uint64_t lines_decoded;
    float snr_db;
    float cfo_hz;
} MeteorStatus;

/* Emits one decoded RGB24 scanline (width * 3 bytes, typically 1568 px wide) */
typedef void (*MeteorLineCallback)(
    const uint8_t *rgb,
    int width,
    int line_index,
    void *userdata
);

MeteorDemodContext *meteor_demod_create(void);
void meteor_demod_destroy(MeteorDemodContext *ctx);
void meteor_demod_reset(MeteorDemodContext *ctx);
void meteor_demod_configure(MeteorDemodContext *ctx, double sample_rate_hz, double if_freq_hz, bool oqpsk);
void meteor_demod_set_line_callback(MeteorDemodContext *ctx, MeteorLineCallback cb, void *userdata);
void meteor_demod_feed_iq_u8(MeteorDemodContext *ctx, const uint8_t *iq, size_t byte_len);
/* Direct soft-symbol input (int8_t I, Q pairs) for deterministic FEC/CADU testing */
void meteor_demod_feed_soft_symbols(MeteorDemodContext *ctx, const int8_t *iq_soft, size_t num_pairs);
void meteor_demod_get_status(MeteorDemodContext *ctx, MeteorStatus *out);
void meteor_demod_get_constellation(MeteorDemodContext *ctx, float *out_xy, int max_points);
void meteor_demod_get_spectrum(MeteorDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* METEOR_DEMOD_H */
