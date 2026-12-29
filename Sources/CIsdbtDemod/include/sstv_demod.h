#ifndef SSTV_DEMOD_H
#define SSTV_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SstvDemodContext SstvDemodContext;

typedef enum {
    SSTV_MODE_AUTO = 0,
    SSTV_MODE_MARTIN_M1 = 1,
    SSTV_MODE_MARTIN_M2 = 2,
    SSTV_MODE_SCOTTIE_S1 = 3,
    SSTV_MODE_SCOTTIE_S2 = 4,
    SSTV_MODE_ROBOT_36 = 5,
    SSTV_MODE_PD120 = 6
} SstvModeId;

typedef struct {
    int state;          /* 0=IDLE, 1=LEADER, 2=VIS, 3=RECEIVING */
    int active_mode;    /* SstvModeId */
    int width;
    int height;
    int current_line;
    int vis_code;
    float inst_freq_hz;
    uint64_t images_decoded;
} SstvStatus;

typedef void (*SstvLineCallback)(
    const uint8_t *rgb_row,
    int width,
    int line_index,
    int total_lines,
    int mode_id,
    void *userdata
);

SstvDemodContext *sstv_demod_create(void);
void sstv_demod_destroy(SstvDemodContext *ctx);
void sstv_demod_reset(SstvDemodContext *ctx);
void sstv_demod_configure(SstvDemodContext *ctx, int mode_override, float slant_ppm);
void sstv_demod_force_start(SstvDemodContext *ctx, int mode_id);
void sstv_demod_force_stop(SstvDemodContext *ctx);
void sstv_demod_set_callback(SstvDemodContext *ctx, SstvLineCallback cb, void *userdata);
void sstv_demod_feed_audio_48k(SstvDemodContext *ctx, const float *mono, int count);
void sstv_demod_get_status(SstvDemodContext *ctx, SstvStatus *out);

#ifdef __cplusplus
}
#endif

#endif /* SSTV_DEMOD_H */
