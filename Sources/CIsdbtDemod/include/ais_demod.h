#ifndef AIS_DEMOD_H
#define AIS_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AisDemodContext AisDemodContext;

typedef struct {
    uint64_t frames_a;
    uint64_t frames_b;
    uint64_t crc_failures;
    float signal_dbfs;
    float snr_db;
} AisStatus;

/* Emits CRC-verified AIS payload bytes (trailing 2-byte CRC removed). channel: 0=A, 1=B */
typedef void (*AisFrameCallback)(
    const uint8_t *payload,
    int payload_len,
    int channel,
    float rssi_dbfs,
    void *userdata
);

AisDemodContext *ais_demod_create(void);
void ais_demod_destroy(AisDemodContext *ctx);
void ais_demod_reset(AisDemodContext *ctx);

void ais_demod_configure(
    AisDemodContext *ctx,
    double sample_rate_hz,
    double if_ch_a_hz,
    double if_ch_b_hz
);

void ais_demod_set_callback(AisDemodContext *ctx, AisFrameCallback cb, void *userdata);
void ais_demod_feed_iq_u8(AisDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void ais_demod_get_status(AisDemodContext *ctx, AisStatus *out);
void ais_demod_get_spectrum(AisDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* AIS_DEMOD_H */
