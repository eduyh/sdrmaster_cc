#ifndef ISDBT_DEMOD_H
#define ISDBT_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    ISDBT_MOD_UNKNOWN = 0,
    ISDBT_MOD_QPSK = 1,
    ISDBT_MOD_16QAM = 2,
    ISDBT_MOD_64QAM = 3,
} IsdbtModulation;

typedef enum {
    ISDBT_RATE_1_2 = 0,
    ISDBT_RATE_2_3 = 1,
    ISDBT_RATE_3_4 = 2,
    ISDBT_RATE_5_6 = 3,
    ISDBT_RATE_7_8 = 4,
    ISDBT_RATE_UNKNOWN = -1,
} IsdbtCodeRate;

typedef struct {
    bool ofdm_locked;
    bool tmcc_locked;
    bool ts_locked;
    float snr_db;
    float mer_db;
    float cfo_hz;
    float sco_ppm;
    float signal_level_dbfs;
    int guard_interval_denom; /* 4, 8, 16, 32 (0 if unknown) */
    int modulation;           /* IsdbtModulation */
    int code_rate_num;        /* e.g. 2 for 2/3 */
    int code_rate_den;        /* e.g. 3 for 2/3 */
    int time_interleaving;    /* Mode 3: 0, 1, 2, 4 */
    int ews_flag;             /* Emergency Warning System flag */
    int partial_reception;    /* 1 if partial reception active */
    uint64_t ts_packets;
    uint64_t rs_corrected_bytes;
    uint64_t rs_uncorrectable;
    float ts_bitrate_kbps;
} IsdbtStatus;

typedef struct IsdbtDemodContext IsdbtDemodContext;

typedef void (*IsdbtTsCallback)(const uint8_t *ts_packet_188, void *userdata);

IsdbtDemodContext *isdbt_demod_create(void);
void isdbt_demod_destroy(IsdbtDemodContext *ctx);
void isdbt_demod_reset(IsdbtDemodContext *ctx);

/* Configure input mode:
 * - if_freq_hz: IF center offset of 1seg center in input stream (e.g. +250000.0 for RTL-SDR, 0.0 for baseband)
 * - sample_rate_hz: input IQ sample rate (e.g. 2048000.0 for RTL-SDR, or 64000000.0/63.0 for baseband)
 */
void isdbt_demod_configure_input(IsdbtDemodContext *ctx, double sample_rate_hz, double if_freq_hz);

/* Optional: override automatic spectrum inversion (default false) */
void isdbt_demod_set_invert_iq(IsdbtDemodContext *ctx, bool invert);

void isdbt_demod_set_ts_callback(IsdbtDemodContext *ctx, IsdbtTsCallback cb, void *userdata);

/* Feed unsigned 8-bit interleaved IQ samples from RTL-SDR (2048000 Hz, +250 kHz IF by default) */
void isdbt_demod_feed_iq_u8(IsdbtDemodContext *ctx, const uint8_t *iq, size_t byte_len);

/* Feed float32 interleaved IQ samples (I0, Q0, I1, Q1, ...) */
void isdbt_demod_feed_iq_cf32(IsdbtDemodContext *ctx, const float *iq_interleaved, size_t complex_count);

void isdbt_demod_get_status(IsdbtDemodContext *ctx, IsdbtStatus *out);

#ifdef __cplusplus
}
#endif

#endif /* ISDBT_DEMOD_H */
