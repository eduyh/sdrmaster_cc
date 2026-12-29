#ifndef WEFAX_NAVTEX_DEMOD_H
#define WEFAX_NAVTEX_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ===== WEFAX (JMH Weather Fax, IOC 576 / LPM 120) ===== */

typedef enum {
    WEFAX_STATE_IDLE    = 0,
    WEFAX_STATE_PHASING = 1,
    WEFAX_STATE_IMAGE   = 2,
} WefaxState;

typedef struct {
    int state;           /* WefaxState */
    int lines_received;
    float signal_level;
    float apt300_level;
    float apt450_level;
} WefaxStatus;

typedef void (*WefaxLineCallback)(
    const uint8_t *pixels,
    int width,
    int line_index,
    void *userdata
);

typedef struct WefaxDemodContext WefaxDemodContext;

WefaxDemodContext *wefax_demod_create(void);
void wefax_demod_destroy(WefaxDemodContext *ctx);
void wefax_demod_reset(WefaxDemodContext *ctx);
void wefax_demod_configure(WefaxDemodContext *ctx, int lpm, int ioc, float slant_ppm, int phase_offset_px);
void wefax_demod_force_start(WefaxDemodContext *ctx);
void wefax_demod_force_stop(WefaxDemodContext *ctx);
void wefax_demod_set_line_callback(WefaxDemodContext *ctx, WefaxLineCallback cb, void *userdata);
void wefax_demod_feed_audio_48k(WefaxDemodContext *ctx, const float *mono, int count);
void wefax_demod_get_status(WefaxDemodContext *ctx, WefaxStatus *out);

/* ===== NAVTEX (SITOR-B / CCIR-476, 100 baud FSK) ===== */

typedef struct {
    bool synced;
    uint64_t chars_decoded;
    uint64_t fec_repaired;
    uint64_t fec_errors;
    float signal_level;
} NavtexStatus;

typedef void (*NavtexCharCallback)(const char *utf8_str, void *userdata);

typedef struct NavtexDemodContext NavtexDemodContext;

NavtexDemodContext *navtex_demod_create(void);
void navtex_demod_destroy(NavtexDemodContext *ctx);
void navtex_demod_reset(NavtexDemodContext *ctx);
void navtex_demod_configure(NavtexDemodContext *ctx, float center_hz, float shift_hz, bool invert, bool japanese_mode);
void navtex_demod_set_char_callback(NavtexDemodContext *ctx, NavtexCharCallback cb, void *userdata);
void navtex_demod_feed_audio_48k(NavtexDemodContext *ctx, const float *mono, int count);
void navtex_demod_get_status(NavtexDemodContext *ctx, NavtexStatus *out);

#ifdef __cplusplus
}
#endif

#endif /* WEFAX_NAVTEX_DEMOD_H */
