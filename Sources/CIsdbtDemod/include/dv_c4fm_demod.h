#ifndef DV_C4FM_DEMOD_H
#define DV_C4FM_DEMOD_H

#include "dprs_demod.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DvC4fmDemodContext DvC4fmDemodContext;

typedef enum {
    DV_C4FM_MODE_AUTO = 0,
    DV_C4FM_MODE_DV   = 1,
    DV_C4FM_MODE_C4FM = 2,
} DvC4fmMode;

typedef struct {
    uint8_t fi;         // 0=Header, 1=Comm, 2=Terminator, 3=Test
    uint8_t dt;         // 0=V/D1, 1=Data, 2=V/D2 (DN), 3=VW
    uint8_t cm;         // 0=Group, 1=RadioID, 3=Individual
    uint8_t fn;         // Frame number 0..7
    uint8_t ft;         // Frame total
    uint8_t dg_id;      // SQ / DG-ID (0..127)
    char src[11];
    char dest[11];
    char downlink[11];
    char uplink[11];
    char radio_id[8];
    bool has_gps;
    double lat_deg;
    double lon_deg;
    float rssi_dbfs;
} YsfFrameInfo;

typedef struct {
    int detected_mode;       // 0=Analog, 1=D-STAR DV, 2=C4FM (YSF)
    bool dv_locked;
    bool ysf_locked;
    bool mbe_available;
    uint64_t dv_headers_ok;
    uint64_t dv_voice_frames;
    uint64_t ysf_fich_ok;
    uint64_t ysf_voice_frames;
    uint8_t ysf_fi;
    uint8_t ysf_dt;
    uint8_t ysf_dg_id;
    char ysf_src[11];
    char ysf_dest[11];
    char ysf_downlink[11];
    char ysf_uplink[11];
    char ysf_radio_id[8];
    bool ysf_has_gps;
    double ysf_lat_deg;
    double ysf_lon_deg;
    float signal_dbfs;
} DvC4fmStatus;

typedef void (*DvC4fmAudioCallback)(
    const float *stereo_interleaved_48khz,
    int num_frames,
    void *userdata
);

typedef void (*YsfFrameCallback)(const YsfFrameInfo *info, void *userdata);

DvC4fmDemodContext *dv_c4fm_demod_create(void);
void dv_c4fm_demod_destroy(DvC4fmDemodContext *ctx);
void dv_c4fm_demod_reset(DvC4fmDemodContext *ctx);

void dv_c4fm_demod_configure(
    DvC4fmDemodContext *ctx,
    double sample_rate_hz,
    double if_freq_hz,
    DvC4fmMode mode
);

void dv_c4fm_demod_set_callbacks(
    DvC4fmDemodContext *ctx,
    DvC4fmAudioCallback audio_cb,
    DprsHeaderCallback dv_hdr_cb,
    DprsSlowDataCallback dv_slow_cb,
    YsfFrameCallback ysf_cb,
    void *userdata
);

void dv_c4fm_demod_feed_iq_u8(DvC4fmDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void dv_c4fm_demod_get_status(DvC4fmDemodContext *ctx, DvC4fmStatus *out);
bool dv_c4fm_demod_is_digital_active(DvC4fmDemodContext *ctx);

#ifdef __cplusplus
}
#endif

#endif /* DV_C4FM_DEMOD_H */
