#ifndef WSPR_DEMOD_H
#define WSPR_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct WsprDemodContext WsprDemodContext;

typedef struct {
    double utc_epoch_sec;
    float snr_db;
    float dt_sec;
    float freq_hz;
    char callsign[16];
    char grid[8];
    int power_dbm;
} WsprSpotC;

typedef struct {
    float slot_progress;
    int slot_seconds_remaining;
    bool decoding;
    uint64_t total_decoded;
    int last_slot_decoded;
    float signal_level;
} WsprStatus;

typedef void (*WsprSpotCallback)(const WsprSpotC *spot, void *userdata);

WsprDemodContext *wspr_demod_create(void);
void wspr_demod_destroy(WsprDemodContext *ctx);
void wspr_demod_reset(WsprDemodContext *ctx);
void wspr_demod_set_callback(WsprDemodContext *ctx, WsprSpotCallback cb, void *userdata);
void wspr_demod_feed_audio_48k(
    WsprDemodContext *ctx,
    const float *mono,
    int count,
    double utc_epoch_sec
);
void wspr_demod_force_decode_now(WsprDemodContext *ctx, double utc_epoch_sec);
void wspr_demod_get_status(WsprDemodContext *ctx, WsprStatus *out);
void wspr_demod_get_waterfall_row(WsprDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* WSPR_DEMOD_H */
