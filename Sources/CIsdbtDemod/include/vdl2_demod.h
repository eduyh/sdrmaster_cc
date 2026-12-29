#ifndef VDL2_DEMOD_H
#define VDL2_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Vdl2DemodContext Vdl2DemodContext;

typedef struct {
    int num_channels;
    uint64_t frames_ok;
    uint64_t crc_failures;
    uint64_t rs_corrected;
    uint64_t chan_ok[4];
    float signal_dbfs;
    float snr_db;
} Vdl2Status;

/* Emits CRC-verified AVLC frame bytes (dst[4] + src[4] + ctrl[1] + info[...], without 0x7E flags or 2-byte FCS) */
typedef void (*Vdl2FrameCallback)(
    const uint8_t *avlc_bytes,
    int avlc_len,
    uint32_t freq_hz,
    float signal_dbfs,
    float freq_err_ppm,
    void *userdata
);

Vdl2DemodContext *vdl2_demod_create(void);
void vdl2_demod_destroy(Vdl2DemodContext *ctx);
void vdl2_demod_reset(Vdl2DemodContext *ctx);

void vdl2_demod_configure(
    Vdl2DemodContext *ctx,
    double sample_rate_hz,
    uint32_t center_freq_hz,
    const uint32_t *chan_freqs_hz,
    int num_chans
);

void vdl2_demod_set_callback(Vdl2DemodContext *ctx, Vdl2FrameCallback cb, void *userdata);
void vdl2_demod_feed_iq_u8(Vdl2DemodContext *ctx, const uint8_t *iq, size_t byte_len);
void vdl2_demod_get_status(Vdl2DemodContext *ctx, Vdl2Status *out);
void vdl2_demod_get_spectrum(Vdl2DemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* VDL2_DEMOD_H */
