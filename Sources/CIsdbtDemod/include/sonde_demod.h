#ifndef SONDE_DEMOD_H
#define SONDE_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    SONDE_TYPE_RS41   = 1,
    SONDE_TYPE_IMS100 = 2,
} SondeType;

typedef struct {
    int type;            /* SondeType */
    char serial[16];     /* e.g. "V1234567" */
    uint32_t frame_num;
    bool has_gps;
    double latitude_deg;
    double longitude_deg;
    double altitude_m;
    double speed_ms;
    double climb_ms;
    bool has_wx;
    double temp_c;
    double humidity_pct;
    float battery_v;
    float snr_db;
} SondeReading;

typedef struct {
    uint64_t rs41_frames;
    uint64_t ims100_frames;
    float signal_dbfs;
    float snr_db;
} SondeStatus;

typedef void (*SondeReadingCallback)(const SondeReading *reading, void *userdata);

typedef struct SondeDemodContext SondeDemodContext;

SondeDemodContext *sonde_demod_create(void);
void sonde_demod_destroy(SondeDemodContext *ctx);
void sonde_demod_reset(SondeDemodContext *ctx);
void sonde_demod_configure(SondeDemodContext *ctx, double sample_rate_hz, double if_freq_hz);
void sonde_demod_set_callback(SondeDemodContext *ctx, SondeReadingCallback cb, void *userdata);
void sonde_demod_feed_iq_u8(SondeDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void sonde_demod_feed_fm_audio_48k(SondeDemodContext *ctx, const float *samples, int count);
void sonde_demod_get_status(SondeDemodContext *ctx, SondeStatus *out);
void sonde_demod_get_spectrum(SondeDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* SONDE_DEMOD_H */
