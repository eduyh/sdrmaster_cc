#ifndef PANO_SCANNER_H
#define PANO_SCANNER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PanoScannerContext PanoScannerContext;

typedef struct {
    uint32_t freq_hz;
    float power_db;
    float peak_db;
    uint32_t hits;
} PanoPeakC;

typedef struct {
    uint32_t start_freq_hz;
    uint32_t end_freq_hz;
    uint32_t current_hop_hz;
    int hop_index;
    int total_hops;
    float sweep_progress;
    uint64_t sweeps_completed;
    float noise_floor_db;
} PanoStatus;

typedef void (*PanoRetuneCallback)(uint32_t next_center_freq_hz, void *userdata);

PanoScannerContext *pano_scanner_create(void);
void pano_scanner_destroy(PanoScannerContext *ctx);
void pano_scanner_reset(PanoScannerContext *ctx);
void pano_scanner_configure(
    PanoScannerContext *ctx,
    uint32_t start_freq_hz,
    uint32_t end_freq_hz,
    double sample_rate_hz,
    float peak_threshold_db
);
void pano_scanner_set_retune_callback(PanoScannerContext *ctx, PanoRetuneCallback cb, void *userdata);
void pano_scanner_confirm_retune(PanoScannerContext *ctx, uint32_t actual_center_hz);
void pano_scanner_feed_iq_u8(PanoScannerContext *ctx, const uint8_t *iq, size_t byte_len);
void pano_scanner_get_status(PanoScannerContext *ctx, PanoStatus *out);
void pano_scanner_get_bins(PanoScannerContext *ctx, float *out_live_db, float *out_peak_db, int bins);
bool pano_scanner_consume_sweep_row(PanoScannerContext *ctx, float *out_row_db, int bins);
int pano_scanner_get_peaks(PanoScannerContext *ctx, PanoPeakC *out_peaks, int max_peaks);
void pano_scanner_clear_peaks(PanoScannerContext *ctx);

#ifdef __cplusplus
}
#endif

#endif /* PANO_SCANNER_H */
