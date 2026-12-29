#ifndef RADIO_DEMOD_H
#define RADIO_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    RADIO_MOD_WFM = 0,
    RADIO_MOD_AM  = 1,
    RADIO_MOD_USB = 2,
    RADIO_MOD_LSB = 3,
    RADIO_MOD_NFM = 4,
} RadioModulation;

typedef struct {
    bool stereo_locked;
    float signal_dbfs;
    float channel_dbfs;
    float snr_db;
    float pilot_level;
    float audio_peak;
    bool squelch_open;
    int modulation;
} RadioStatus;

typedef struct RadioDemodContext RadioDemodContext;

typedef void (*RadioAudioCallback)(
    const float *stereo_interleaved_48khz,
    int num_frames,
    void *userdata
);

RadioDemodContext *radio_demod_create(void);
void radio_demod_destroy(RadioDemodContext *ctx);
void radio_demod_reset(RadioDemodContext *ctx);

void radio_demod_configure(
    RadioDemodContext *ctx,
    double sample_rate_hz,
    double if_freq_hz,
    RadioModulation mod,
    bool stereo_enabled,
    float bandwidth_hz
);

void radio_demod_set_squelch(RadioDemodContext *ctx, float squelch_dbfs);
void radio_demod_set_linear_agc(RadioDemodContext *ctx, bool enabled);
void radio_demod_clear_spectrum(RadioDemodContext *ctx);
void radio_demod_set_audio_callback(RadioDemodContext *ctx, RadioAudioCallback cb, void *userdata);
void radio_demod_feed_iq_u8(RadioDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void radio_demod_get_status(RadioDemodContext *ctx, RadioStatus *out);
void radio_demod_get_spectrum(RadioDemodContext *ctx, float *out_db, int bins);
void radio_demod_get_spectrum_span(RadioDemodContext *ctx, float *out_db, int bins, float span_hz);

#ifdef __cplusplus
}
#endif

#endif /* RADIO_DEMOD_H */
