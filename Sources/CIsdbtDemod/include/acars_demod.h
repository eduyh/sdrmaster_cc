#ifndef ACARS_DEMOD_H
#define ACARS_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AcarsDemodContext AcarsDemodContext;

typedef struct {
    int num_channels;
    uint64_t messages_ok;
    uint64_t crc_failures;
    uint64_t chan_ok[4];
    uint64_t chan_crc_bad[4];
    float signal_dbfs;
    float snr_db;
} AcarsStatus;

/* Emits decoded ACARS bytes (from byte after SOH up to and including ETX/ETB, parity masked to 7-bit) */
typedef void (*AcarsFrameCallback)(
    const uint8_t *msg_bytes,
    int msg_len,
    uint32_t freq_hz,
    float signal_dbfs,
    void *userdata
);

AcarsDemodContext *acars_demod_create(void);
void acars_demod_destroy(AcarsDemodContext *ctx);
void acars_demod_reset(AcarsDemodContext *ctx);

void acars_demod_configure(
    AcarsDemodContext *ctx,
    double sample_rate_hz,
    uint32_t center_freq_hz,
    const uint32_t *chan_freqs_hz,
    int num_chans
);

void acars_demod_set_callback(AcarsDemodContext *ctx, AcarsFrameCallback cb, void *userdata);
void acars_demod_feed_iq_u8(AcarsDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void acars_demod_feed_audio_24k(AcarsDemodContext *ctx, int chan_idx, const float *samples, int count);
void acars_demod_get_status(AcarsDemodContext *ctx, AcarsStatus *out);
void acars_demod_get_spectrum(AcarsDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* ACARS_DEMOD_H */
