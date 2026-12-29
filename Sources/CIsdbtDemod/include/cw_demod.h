#ifndef CW_DEMOD_H
#define CW_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CwDemodContext CwDemodContext;

typedef struct {
    float wpm;
    float tone_hz;
    float snr_db;
    bool key_down;
    uint64_t chars_decoded;
    float signal_level;
} CwStatus;

typedef void (*CwCharCallback)(const char *utf8_str, void *userdata);

CwDemodContext *cw_demod_create(void);
void cw_demod_destroy(CwDemodContext *ctx);
void cw_demod_reset(CwDemodContext *ctx);

void cw_demod_configure(
    CwDemodContext *ctx,
    float tone_hz,
    float bandwidth_hz,
    bool auto_track_tone,
    bool japanese_wabun,
    float fixed_wpm
);

void cw_demod_set_char_callback(CwDemodContext *ctx, CwCharCallback cb, void *userdata);
void cw_demod_feed_audio_48k(CwDemodContext *ctx, const float *mono, int count);
void cw_demod_get_status(CwDemodContext *ctx, CwStatus *out);
void cw_demod_get_audio_spectrum(CwDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* CW_DEMOD_H */
