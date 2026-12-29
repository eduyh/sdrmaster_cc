#ifndef APRS_DEMOD_H
#define APRS_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AprsDemodContext AprsDemodContext;

typedef struct {
    uint64_t frames_1200;
    uint64_t frames_9600;
    uint64_t crc_failures;
    float signal_dbfs;
    float snr_db;
} AprsStatus;

/* Emits CRC-16 verified AX.25 frame bytes (trailing 2-byte FCS removed). */
typedef void (*AprsFrameCallback)(
    const uint8_t *ax25_frame,
    int len,
    int baud_rate,
    uint32_t freq_hz,
    float rssi_dbfs,
    void *userdata
);

/* Emits stereo-interleaved 48 kHz monitor audio from the active primary channel. */
typedef void (*AprsAudioCallback)(
    const float *stereo_interleaved_48khz,
    int num_frames,
    void *userdata
);

AprsDemodContext *aprs_demod_create(void);
void aprs_demod_destroy(AprsDemodContext *ctx);
void aprs_demod_reset(AprsDemodContext *ctx);

void aprs_demod_configure(
    AprsDemodContext *ctx,
    double sample_rate_hz,
    uint32_t center_freq_hz,
    uint32_t freq_1200_hz,
    bool enable_1200,
    uint32_t freq_9600_hz,
    bool enable_9600
);

void aprs_demod_set_callback(AprsDemodContext *ctx, AprsFrameCallback cb, void *userdata);
void aprs_demod_set_audio_callback(AprsDemodContext *ctx, AprsAudioCallback cb, void *userdata);
void aprs_demod_feed_iq_u8(AprsDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void aprs_demod_get_status(AprsDemodContext *ctx, AprsStatus *out);
void aprs_demod_get_spectrum(AprsDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* APRS_DEMOD_H */
