#ifndef DCR_DEMOD_H
#define DCR_DEMOD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DcrDemodContext DcrDemodContext;

typedef struct {
    bool locked;
    bool mbe_available;
    bool voice_active;
    bool is_encrypted;
    bool polarity_inverted;
    uint16_t user_code;    // 0..511, or 0xFFFF if unknown
    uint8_t call_type;     // 0=Unknown, 1=Group/All, 2=Individual, 3=Data
    uint8_t cipher_type;   // 0=Plain, 1=Scrambler(15-bit), 2=Other
    uint8_t lich_raw;
    uint8_t message_type;
    uint32_t src_id;
    uint32_t dst_id;
    uint64_t frames_synced;
    uint64_t sacch_ok;
    uint64_t voice_frames;
    float signal_dbfs;
} DcrStatus;

typedef struct {
    uint16_t user_code;    // 0..511, or 0xFFFF if unknown
    uint8_t call_type;     // 0=Unknown, 1=Group/All, 2=Individual, 3=Data
    uint8_t cipher_type;   // 0=Plain, 1=Scrambler(15-bit), 2=Other
    uint8_t message_type;
    uint32_t src_id;
    uint32_t dst_id;
    float rssi_dbfs;
    char summary[96];
} DcrEvent;

typedef void (*DcrAudioCallback)(
    const float *stereo_interleaved_48khz,
    int num_frames,
    void *userdata
);

typedef void (*DcrEventCallback)(const DcrEvent *ev, void *userdata);

DcrDemodContext *dcr_demod_create(void);
void dcr_demod_destroy(DcrDemodContext *ctx);
void dcr_demod_reset(DcrDemodContext *ctx);

void dcr_demod_configure(
    DcrDemodContext *ctx,
    double sample_rate_hz,
    double if_freq_hz
);

void dcr_demod_set_callbacks(
    DcrDemodContext *ctx,
    DcrAudioCallback audio_cb,
    DcrEventCallback event_cb,
    void *userdata
);

void dcr_demod_feed_iq_u8(DcrDemodContext *ctx, const uint8_t *iq, size_t byte_len);
void dcr_demod_get_status(DcrDemodContext *ctx, DcrStatus *out);
bool dcr_demod_is_voice_active(DcrDemodContext *ctx);

#ifdef __cplusplus
}
#endif

#endif /* DCR_DEMOD_H */
