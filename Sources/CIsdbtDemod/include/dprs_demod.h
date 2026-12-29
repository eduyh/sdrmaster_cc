#ifndef DPRS_DEMOD_H
#define DPRS_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DprsDemodContext DprsDemodContext;

typedef struct {
    uint8_t flags[3];
    char rpt2[9];
    char rpt1[9];
    char your_call[9];
    char my_call[9];
    char my_ext[5];
    float rssi_dbfs;
} DprsHeaderInfo;

typedef struct {
    bool voice_sync_locked;
    uint64_t headers_ok;
    uint64_t headers_crc_err;
    uint64_t slow_frames_ok;
    float signal_dbfs;
    float snr_db;
} DprsStatus;

typedef void (*DprsHeaderCallback)(const DprsHeaderInfo *hdr, void *userdata);

/* kind: 0 = GPS/D-PRS (0x3x bytes), 1 = 20-byte short message (0x4x) */
typedef void (*DprsSlowDataCallback)(
    int kind,
    const uint8_t *data,
    int len,
    void *userdata
);

DprsDemodContext *dprs_demod_create(void);
void dprs_demod_destroy(DprsDemodContext *ctx);
void dprs_demod_reset(DprsDemodContext *ctx);

void dprs_demod_configure(
    DprsDemodContext *ctx,
    double sample_rate_hz,
    double if_freq_hz
);

void dprs_demod_set_callbacks(
    DprsDemodContext *ctx,
    DprsHeaderCallback header_cb,
    DprsSlowDataCallback slow_cb,
    void *userdata
);

void dprs_demod_feed_iq_u8(DprsDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void dprs_demod_get_status(DprsDemodContext *ctx, DprsStatus *out);
void dprs_demod_get_spectrum(DprsDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* DPRS_DEMOD_H */
