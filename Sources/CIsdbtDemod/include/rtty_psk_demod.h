#ifndef RTTY_PSK_DEMOD_H
#define RTTY_PSK_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RttyPskDemodContext RttyPskDemodContext;

typedef enum {
    RTTY_PSK_MODE_RTTY = 0,
    RTTY_PSK_MODE_BPSK31 = 1
} RttyPskMode;

typedef struct {
    int mode;               /* RttyPskMode */
    float carrier_hz;
    float snr_db;
    bool carrier_detected;
    uint64_t chars_decoded;
    float signal_level;
} RttyPskStatus;

typedef void (*RttyPskCharCallback)(const char *utf8_text, void *userdata);

RttyPskDemodContext *rtty_psk_demod_create(void);
void rtty_psk_demod_destroy(RttyPskDemodContext *ctx);
void rtty_psk_demod_reset(RttyPskDemodContext *ctx);
void rtty_psk_demod_configure(
    RttyPskDemodContext *ctx,
    int mode,
    float center_hz,
    float rtty_baud,
    float rtty_shift_hz,
    bool rtty_invert,
    bool rtty_usos,
    bool psk_afc
);
void rtty_psk_demod_set_callback(RttyPskDemodContext *ctx, RttyPskCharCallback cb, void *userdata);
void rtty_psk_demod_feed_audio_48k(RttyPskDemodContext *ctx, const float *mono, int count);
void rtty_psk_demod_get_status(RttyPskDemodContext *ctx, RttyPskStatus *out);
void rtty_psk_demod_get_audio_spectrum(RttyPskDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* RTTY_PSK_DEMOD_H */
