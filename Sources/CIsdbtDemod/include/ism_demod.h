#ifndef ISM_DEMOD_H
#define ISM_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct IsmDemodContext IsmDemodContext;

typedef struct {
    char protocol[32];
    char device_id[32];
    int channel;
    bool has_temp;
    float temp_c;
    bool has_humidity;
    int humidity_pct;
    int battery_ok;     /* -1 unknown, 0 low, 1 ok */
    char state_text[64];
    char raw_hex[64];
    int pulse_count;
    float rssi_dbfs;
    uint32_t freq_hz;
} IsmEventC;

typedef struct {
    float signal_dbfs;
    float snr_db;
    uint64_t bursts_detected;
    uint64_t packets_decoded;
} IsmStatus;

typedef void (*IsmEventCallback)(const IsmEventC *ev, void *userdata);

IsmDemodContext *ism_demod_create(void);
void ism_demod_destroy(IsmDemodContext *ctx);
void ism_demod_reset(IsmDemodContext *ctx);
void ism_demod_configure(
    IsmDemodContext *ctx,
    double sample_rate_hz,
    double if_offset_hz,
    uint32_t rf_freq_hz
);
void ism_demod_set_callback(IsmDemodContext *ctx, IsmEventCallback cb, void *userdata);
void ism_demod_feed_iq_u8(IsmDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void ism_demod_get_status(IsmDemodContext *ctx, IsmStatus *out);
void ism_demod_get_spectrum(IsmDemodContext *ctx, float *out_db, int bins);

#ifdef __cplusplus
}
#endif

#endif /* ISM_DEMOD_H */
