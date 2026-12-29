#ifndef ADSB_DEMOD_H
#define ADSB_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AdsbDemodContext AdsbDemodContext;

typedef struct {
    uint64_t preambles_detected;
    uint64_t frames_valid;
    uint64_t frames_fixed_1bit;
    uint64_t crc_failures;
    float signal_dbfs;
    float noise_floor_dbfs;
} AdsbStatus;

typedef void (*AdsbFrameCallback)(
    const uint8_t *bytes,
    int byte_len,
    float signal_dbfs,
    int bits_corrected,
    void *userdata
);

AdsbDemodContext *adsb_demod_create(void);
void adsb_demod_destroy(AdsbDemodContext *ctx);
void adsb_demod_reset(AdsbDemodContext *ctx);
void adsb_demod_set_callback(AdsbDemodContext *ctx, AdsbFrameCallback cb, void *userdata);
void adsb_demod_feed_iq_u8(AdsbDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void adsb_demod_get_status(AdsbDemodContext *ctx, AdsbStatus *out);
void adsb_demod_get_spectrum(AdsbDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* ADSB_DEMOD_H */
