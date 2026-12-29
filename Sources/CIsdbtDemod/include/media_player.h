#ifndef MEDIA_PLAYER_H
#define MEDIA_PLAYER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    MEDIA_INTERP_OFF = 0,
    MEDIA_INTERP_30FPS = 1,
    MEDIA_INTERP_60FPS = 2,
} MediaInterpMode;

typedef struct MediaPlayer MediaPlayer;

typedef void (*MediaVideoCallback)(
    const uint8_t *bgra,
    int width,
    int height,
    int stride,
    double pts_sec,
    void *userdata
);

typedef void (*MediaAudioCallback)(
    const float *stereo_interleaved_48khz,
    int num_frames,
    double pts_sec,
    void *userdata
);

typedef struct {
    bool playing;
    bool has_video;
    bool has_audio;
    int video_width;
    int video_height;
    uint64_t video_frames_decoded;
    uint64_t audio_frames_decoded;
    uint64_t bytes_buffered;
    double last_video_pts;
    double last_audio_pts;
    double output_fps;
} MediaPlayerStats;

MediaPlayer *media_player_create(void);
void media_player_destroy(MediaPlayer *mp);

void media_player_push_ts(MediaPlayer *mp, const uint8_t *data, size_t len);
void media_player_reset(MediaPlayer *mp);
void media_player_set_interp_mode(MediaPlayer *mp, MediaInterpMode mode);

int media_player_start(
    MediaPlayer *mp,
    MediaVideoCallback video_cb,
    MediaAudioCallback audio_cb,
    void *userdata
);
void media_player_stop(MediaPlayer *mp);

void media_player_get_stats(MediaPlayer *mp, MediaPlayerStats *out);

#ifdef __cplusplus
}
#endif

#endif /* MEDIA_PLAYER_H */
