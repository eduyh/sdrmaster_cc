#ifndef FT8_DEMOD_H
#define FT8_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Ft8DemodContext Ft8DemodContext;

typedef struct {
    double utc_epoch_sec;
    float snr_db;
    float dt_sec;
    float freq_hz;
    char text[64];
    char call_to[20];
    char call_de[20];
    char extra[20];
} Ft8Message;

typedef struct {
    float slot_progress;
    int slot_seconds_remaining;
    bool decoding;
    uint64_t total_decoded;
    int last_slot_decoded;
    float signal_level;
} Ft8Status;

typedef void (*Ft8MessageCallback)(const Ft8Message *msg, void *userdata);

Ft8DemodContext *ft8_demod_create(void);
void ft8_demod_destroy(Ft8DemodContext *ctx);
void ft8_demod_reset(Ft8DemodContext *ctx);

void ft8_demod_set_callback(Ft8DemodContext *ctx, Ft8MessageCallback cb, void *userdata);
void ft8_demod_feed_audio_48k(
    Ft8DemodContext *ctx,
    const float *mono,
    int count,
    double utc_epoch_sec
);
void ft8_demod_force_decode_now(Ft8DemodContext *ctx, double utc_epoch_sec);
void ft8_demod_get_status(Ft8DemodContext *ctx, Ft8Status *out);
void ft8_demod_get_waterfall_row(Ft8DemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* FT8_DEMOD_H */
