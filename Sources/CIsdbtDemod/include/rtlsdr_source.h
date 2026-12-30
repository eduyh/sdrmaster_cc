#ifndef RTLSDR_SOURCE_H
#define RTLSDR_SOURCE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int index;
    char name[256];
    char manufacturer[256];
    char product[256];
    char serial[256];
    bool is_blog_v4;
} RtlDeviceInfo;

typedef struct RtlSdrSource RtlSdrSource;

typedef void (*RtlIqCallback)(const uint8_t *buf, size_t len, void *userdata);

int rtlsdr_src_list_devices(RtlDeviceInfo *out_devices, int max_devices);

RtlSdrSource *rtlsdr_src_create(void);
void rtlsdr_src_destroy(RtlSdrSource *src);

int rtlsdr_src_open(RtlSdrSource *src, int device_index);
void rtlsdr_src_close(RtlSdrSource *src);
bool rtlsdr_src_is_open(RtlSdrSource *src);

/* Tune Japanese UHF channel 13..52 with -250 kHz IF offset */
int rtlsdr_src_tune_channel(RtlSdrSource *src, int uhf_ch);
int rtlsdr_src_tune_freq(RtlSdrSource *src, uint32_t center_freq_hz);
uint32_t rtlsdr_src_get_tuned_freq(RtlSdrSource *src);

/* Returns exact center frequency in Hz for UHF channel (13..52), 0 if invalid */
uint32_t rtlsdr_src_uhf_channel_freq_hz(int uhf_ch);

int rtlsdr_src_set_gain_auto(RtlSdrSource *src, bool auto_gain);
int rtlsdr_src_set_gain_tenth_db(RtlSdrSource *src, int gain_tenth_db);
int rtlsdr_src_get_effective_gain_tenth_db(RtlSdrSource *src);
int rtlsdr_src_get_gains(RtlSdrSource *src, int *out_gains_tenth_db, int max_gains);
int rtlsdr_src_set_ppm(RtlSdrSource *src, int ppm);
int rtlsdr_src_get_tuner_type(RtlSdrSource *src);
bool rtlsdr_src_is_blog_v4(RtlSdrSource *src);
int rtlsdr_src_set_bias_tee(RtlSdrSource *src, bool enabled);
int rtlsdr_src_get_device_index_by_serial(const char *serial);
int rtlsdr_src_set_direct_sampling(RtlSdrSource *src, int mode);
int rtlsdr_src_set_sample_rate(RtlSdrSource *src, uint32_t rate_hz);

int rtlsdr_src_start(RtlSdrSource *src, RtlIqCallback cb, void *userdata);
void rtlsdr_src_stop(RtlSdrSource *src);
bool rtlsdr_src_is_running(RtlSdrSource *src);

#ifdef __cplusplus
}
#endif

#endif /* RTLSDR_SOURCE_H */
