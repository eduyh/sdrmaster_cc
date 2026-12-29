#include "include/media_player.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/imgutils.h>
#include <libavutil/mem.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <deque>
#include <mutex>
#include <thread>
#include <vector>

namespace {

constexpr size_t RING_CAP = 2 * 1024 * 1024; // 2 MB TS ring buffer
constexpr size_t AVIO_BUF_SIZE = 32 * 1024;
constexpr size_t MAX_VIDEO_QUEUE = 12;

class TsRingBuffer {
public:
    TsRingBuffer() : buf_(RING_CAP) {}

    void push(const uint8_t *data, size_t len) {
        if (!data || len == 0) return;
        std::lock_guard<std::mutex> lock(mtx_);
        if (len >= RING_CAP) {
            data += (len - RING_CAP);
            len = RING_CAP;
            head_ = tail_ = count_ = 0;
        }
        if (count_ + len > RING_CAP) {
            size_t drop = (count_ + len) - RING_CAP;
            head_ = (head_ + drop) % RING_CAP;
            count_ -= drop;
        }
        size_t first = std::min(len, RING_CAP - tail_);
        std::memcpy(&buf_[tail_], data, first);
        if (len > first) {
            std::memcpy(&buf_[0], data + first, len - first);
        }
        tail_ = (tail_ + len) % RING_CAP;
        count_ += len;
        cv_.notify_one();
    }

    int read(uint8_t *out, int max_len, std::atomic<bool> &stop_flag, uint64_t my_gen, std::atomic<uint64_t> &cur_gen) {
        std::unique_lock<std::mutex> lock(mtx_);
        while (count_ == 0 && !stop_flag.load() && cur_gen.load() == my_gen) {
            cv_.wait_for(lock, std::chrono::milliseconds(50));
        }
        if (stop_flag.load() || cur_gen.load() != my_gen) {
            return AVERROR_EOF;
        }
        size_t n = std::min(static_cast<size_t>(max_len), count_);
        size_t first = std::min(n, RING_CAP - head_);
        std::memcpy(out, &buf_[head_], first);
        if (n > first) {
            std::memcpy(out + first, &buf_[0], n - first);
        }
        head_ = (head_ + n) % RING_CAP;
        count_ -= n;
        return static_cast<int>(n);
    }

    void clear() {
        std::lock_guard<std::mutex> lock(mtx_);
        head_ = tail_ = count_ = 0;
        cv_.notify_all();
    }

    void wake() {
        cv_.notify_all();
    }

    size_t size() const {
        std::lock_guard<std::mutex> lock(mtx_);
        return count_;
    }

private:
    mutable std::mutex mtx_;
    std::condition_variable cv_;
    std::vector<uint8_t> buf_;
    size_t head_ = 0;
    size_t tail_ = 0;
    size_t count_ = 0;
};

struct PendingVideoFrame {
    std::vector<uint8_t> bgra;
    int width = 0;
    int height = 0;
    int stride = 0;
    double pts_sec = 0.0;
    uint64_t gen = 0;
};

struct InterpGraph {
    AVFilterGraph *graph = nullptr;
    AVFilterContext *src_ctx = nullptr;
    AVFilterContext *sink_ctx = nullptr;
    int width = 0;
    int height = 0;
    AVPixelFormat pix_fmt = AV_PIX_FMT_NONE;
    int target_fps = 0;

    ~InterpGraph() { destroy(); }

    void destroy() {
        if (graph) {
            avfilter_graph_free(&graph);
            graph = nullptr;
        }
        src_ctx = nullptr;
        sink_ctx = nullptr;
        width = 0;
        height = 0;
        pix_fmt = AV_PIX_FMT_NONE;
        target_fps = 0;
    }

    bool ensure(int w, int h, AVPixelFormat fmt, int fps) {
        if (fps <= 0) {
            destroy();
            return false;
        }
        if (graph && width == w && height == h && pix_fmt == fmt && target_fps == fps) {
            return true;
        }
        destroy();

        const AVFilter *buffersrc = avfilter_get_by_name("buffer");
        const AVFilter *buffersink = avfilter_get_by_name("buffersink");
        if (!buffersrc || !buffersink) return false;

        graph = avfilter_graph_alloc();
        if (!graph) return false;

        char args[256];
        std::snprintf(
            args, sizeof(args),
            "video_size=%dx%d:pix_fmt=%d:time_base=1/90000:pixel_aspect=1/1",
            w, h, static_cast<int>(fmt)
        );
        if (avfilter_graph_create_filter(&src_ctx, buffersrc, "in", args, nullptr, graph) < 0) {
            destroy();
            return false;
        }
        if (avfilter_graph_create_filter(&sink_ctx, buffersink, "out", nullptr, nullptr, graph) < 0) {
            destroy();
            return false;
        }

        AVFilterInOut *outputs = avfilter_inout_alloc();
        AVFilterInOut *inputs = avfilter_inout_alloc();
        if (!outputs || !inputs) {
            avfilter_inout_free(&outputs);
            avfilter_inout_free(&inputs);
            destroy();
            return false;
        }
        outputs->name = av_strdup("in");
        outputs->filter_ctx = src_ctx;
        outputs->pad_idx = 0;
        outputs->next = nullptr;

        inputs->name = av_strdup("out");
        inputs->filter_ctx = sink_ctx;
        inputs->pad_idx = 0;
        inputs->next = nullptr;

        char desc[160];
        std::snprintf(
            desc, sizeof(desc),
            "minterpolate=fps=%d:mi_mode=mci:mc_mode=obmc:me_mode=bidir:vsbmc=1",
            fps
        );
        int ret = avfilter_graph_parse_ptr(graph, desc, &inputs, &outputs, nullptr);
        avfilter_inout_free(&outputs);
        avfilter_inout_free(&inputs);
        if (ret < 0 || avfilter_graph_config(graph, nullptr) < 0) {
            destroy();
            return false;
        }

        width = w;
        height = h;
        pix_fmt = fmt;
        target_fps = fps;
        return true;
    }
};

} // namespace

struct MediaPlayer {
    TsRingBuffer ring;
    std::atomic<bool> stop_flag{true};
    std::atomic<uint64_t> gen{0};
    std::atomic<int> interp_mode{MEDIA_INTERP_OFF};
    std::thread worker;
    std::thread presenter;

    MediaVideoCallback video_cb = nullptr;
    MediaAudioCallback audio_cb = nullptr;
    void *userdata = nullptr;

    std::atomic<bool> playing{false};
    std::atomic<bool> has_video{false};
    std::atomic<bool> has_audio{false};
    std::atomic<int> video_width{0};
    std::atomic<int> video_height{0};
    std::atomic<uint64_t> video_frames_decoded{0};
    std::atomic<uint64_t> audio_frames_decoded{0};
    std::atomic<double> last_video_pts{0.0};
    std::atomic<double> last_audio_pts{0.0};
    std::atomic<double> output_fps{0.0};

    // Decoupled video presentation queue
    std::mutex vq_mtx;
    std::condition_variable vq_cv;
    std::deque<PendingVideoFrame> vq;
    std::atomic<double> shared_audio_pts{-1.0};

    struct IoContext {
        MediaPlayer *mp;
        uint64_t gen;
    };

    static int avio_read(void *opaque, uint8_t *buf, int buf_size) {
        auto *io = static_cast<IoContext *>(opaque);
        if (!io || !io->mp) return AVERROR_EOF;
        return io->mp->ring.read(buf, buf_size, io->mp->stop_flag, io->gen, io->mp->gen);
    }

    static int interrupt_cb(void *opaque) {
        auto *io = static_cast<IoContext *>(opaque);
        if (!io || !io->mp) return 1;
        return (io->mp->stop_flag.load() || io->mp->gen.load() != io->gen) ? 1 : 0;
    }

    void clear_video_queue() {
        std::lock_guard<std::mutex> lock(vq_mtx);
        vq.clear();
        vq_cv.notify_all();
    }

    void push_video_frame(PendingVideoFrame &&f) {
        std::lock_guard<std::mutex> lock(vq_mtx);
        while (vq.size() >= MAX_VIDEO_QUEUE) {
            vq.pop_front();
        }
        vq.push_back(std::move(f));
        vq_cv.notify_one();
    }

    void presenter_loop() {
        using Clock = std::chrono::steady_clock;
        auto wall_origin = Clock::now();
        double pts_origin = -1.0;
        uint64_t active_gen = 0;

        auto fps_window_start = Clock::now();
        int fps_count = 0;

        while (!stop_flag.load()) {
            PendingVideoFrame item;
            {
                std::unique_lock<std::mutex> lock(vq_mtx);
                vq_cv.wait_for(lock, std::chrono::milliseconds(40), [this]() {
                    return !vq.empty() || stop_flag.load();
                });
                if (stop_flag.load()) break;
                if (vq.empty()) continue;
                item = std::move(vq.front());
                vq.pop_front();
            }

            if (item.gen != gen.load()) {
                continue;
            }
            if (active_gen != item.gen) {
                active_gen = item.gen;
                pts_origin = -1.0;
                wall_origin = Clock::now();
            }

            if (item.pts_sec >= 0.0) {
                if (pts_origin < 0.0) {
                    pts_origin = item.pts_sec;
                    wall_origin = Clock::now();
                } else {
                    double target_elapsed = item.pts_sec - pts_origin;
                    double wall_elapsed = std::chrono::duration<double>(Clock::now() - wall_origin).count();
                    double diff = target_elapsed - wall_elapsed;
                    if (diff > 0.002 && diff < 0.25) {
                        std::this_thread::sleep_for(std::chrono::duration<double>(diff));
                    } else if (diff < -0.5 || diff > 1.5) {
                        pts_origin = item.pts_sec;
                        wall_origin = Clock::now();
                    }
                }
            }

            if (stop_flag.load() || item.gen != gen.load()) continue;
            if (video_cb) {
                video_cb(item.bgra.data(), item.width, item.height, item.stride, item.pts_sec, userdata);
            }

            fps_count++;
            double win = std::chrono::duration<double>(Clock::now() - fps_window_start).count();
            if (win >= 1.0) {
                output_fps.store(static_cast<double>(fps_count) / win);
                fps_count = 0;
                fps_window_start = Clock::now();
            }
        }
        output_fps.store(0.0);
    }

    void run_loop() {
        while (!stop_flag.load()) {
            uint64_t my_gen = gen.load();
            has_video.store(false);
            has_audio.store(false);
            video_width.store(0);
            video_height.store(0);
            shared_audio_pts.store(-1.0);

            while (!stop_flag.load() && gen.load() == my_gen && ring.size() < 188 * 20) {
                std::this_thread::sleep_for(std::chrono::milliseconds(40));
            }
            if (stop_flag.load() || gen.load() != my_gen) continue;

            decode_session(my_gen);
            if (!stop_flag.load() && gen.load() == my_gen) {
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            }
        }
        playing.store(false);
    }

    void emit_frame_to_queue(
        AVFrame *frame,
        SwsContext *&sws,
        int &sws_w,
        int &sws_h,
        AVPixelFormat &sws_fmt,
        double pts_sec,
        uint64_t my_gen
    ) {
        int w = frame->width;
        int h = frame->height;
        auto pix = static_cast<AVPixelFormat>(frame->format);
        if (w <= 0 || h <= 0) return;

        if (!sws || sws_w != w || sws_h != h || sws_fmt != pix) {
            sws_freeContext(sws);
            sws = sws_getContext(w, h, pix, w, h, AV_PIX_FMT_BGRA, SWS_BICUBIC, nullptr, nullptr, nullptr);
            sws_w = w;
            sws_h = h;
            sws_fmt = pix;
            video_width.store(w);
            video_height.store(h);
        }
        if (!sws) return;

        PendingVideoFrame out;
        out.width = w;
        out.height = h;
        out.stride = w * 4;
        out.pts_sec = pts_sec;
        out.gen = my_gen;
        out.bgra.resize(static_cast<size_t>(out.stride * h));
        uint8_t *dst_data[4] = {out.bgra.data(), nullptr, nullptr, nullptr};
        int dst_linesize[4] = {out.stride, 0, 0, 0};

        sws_scale(sws, frame->data, frame->linesize, 0, h, dst_data, dst_linesize);
        last_video_pts.store(pts_sec);
        video_frames_decoded.fetch_add(1);
        push_video_frame(std::move(out));
    }

    void decode_session(uint64_t my_gen) {
        IoContext io_ctx{this, my_gen};
        auto *avio_buf = static_cast<uint8_t *>(av_malloc(AVIO_BUF_SIZE));
        if (!avio_buf) return;

        AVIOContext *avio = avio_alloc_context(
            avio_buf, static_cast<int>(AVIO_BUF_SIZE), 0, &io_ctx,
            &MediaPlayer::avio_read, nullptr, nullptr
        );
        if (!avio) {
            av_free(avio_buf);
            return;
        }

        AVFormatContext *fmt = avformat_alloc_context();
        if (!fmt) {
            avio_context_free(&avio);
            return;
        }
        fmt->pb = avio;
        fmt->flags |= AVFMT_FLAG_CUSTOM_IO | AVFMT_FLAG_NOBUFFER;
        fmt->interrupt_callback.callback = &MediaPlayer::interrupt_cb;
        fmt->interrupt_callback.opaque = &io_ctx;
        fmt->probesize = 256 * 1024;
        fmt->max_analyze_duration = 1500000;

        const AVInputFormat *ts_fmt = av_find_input_format("mpegts");
        if (avformat_open_input(&fmt, nullptr, ts_fmt, nullptr) < 0) {
            avformat_free_context(fmt);
            avio_context_free(&avio);
            return;
        }

        if (avformat_find_stream_info(fmt, nullptr) < 0) {
            avformat_close_input(&fmt);
            avio_context_free(&avio);
            return;
        }

        int v_idx = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
        int a_idx = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0);

        AVCodecContext *v_dec = nullptr;
        AVCodecContext *a_dec = nullptr;
        SwsContext *sws = nullptr;
        SwrContext *swr = nullptr;
        InterpGraph interp;

        if (v_idx >= 0) {
            AVStream *vs = fmt->streams[v_idx];
            const AVCodec *vc = avcodec_find_decoder(vs->codecpar->codec_id);
            if (vc) {
                v_dec = avcodec_alloc_context3(vc);
                if (v_dec && avcodec_parameters_to_context(v_dec, vs->codecpar) >= 0) {
                    v_dec->thread_count = 2;
                    if (avcodec_open2(v_dec, vc, nullptr) == 0) {
                        has_video.store(true);
                    } else {
                        avcodec_free_context(&v_dec);
                    }
                } else {
                    avcodec_free_context(&v_dec);
                }
            }
        }

        if (a_idx >= 0) {
            AVStream *as = fmt->streams[a_idx];
            const AVCodec *ac = avcodec_find_decoder(as->codecpar->codec_id);
            if (ac) {
                a_dec = avcodec_alloc_context3(ac);
                if (a_dec && avcodec_parameters_to_context(a_dec, as->codecpar) >= 0) {
                    if (avcodec_open2(a_dec, ac, nullptr) == 0) {
                        has_audio.store(true);
                    } else {
                        avcodec_free_context(&a_dec);
                    }
                } else {
                    avcodec_free_context(&a_dec);
                }
            }
        }

        AVPacket *pkt = av_packet_alloc();
        AVFrame *frame = av_frame_alloc();
        AVFrame *filt_frame = av_frame_alloc();
        std::vector<float> audio_out_buf(8192 * 2);
        int sws_w = 0, sws_h = 0;
        AVPixelFormat sws_fmt = AV_PIX_FMT_NONE;

        int64_t norm_pts_90k = 0;
        int64_t last_raw_pts = AV_NOPTS_VALUE;
        int last_interp_mode = interp_mode.load();

        while (!stop_flag.load() && gen.load() == my_gen) {
            int ret = av_read_frame(fmt, pkt);
            if (ret < 0) {
                if (ret == AVERROR(EAGAIN)) continue;
                break;
            }

            if (v_dec && pkt->stream_index == v_idx) {
                if (avcodec_send_packet(v_dec, pkt) >= 0) {
                    while (avcodec_receive_frame(v_dec, frame) == 0) {
                        // Compute monotonic normalized PTS (90 kHz ticks)
                        int64_t raw_pts = frame->best_effort_timestamp;
                        if (raw_pts != AV_NOPTS_VALUE && last_raw_pts != AV_NOPTS_VALUE) {
                            int64_t delta = raw_pts - last_raw_pts;
                            if (delta > 0 && delta < 90000) {
                                norm_pts_90k += delta;
                            } else {
                                norm_pts_90k += 6006; // fallback ~14.985 fps
                            }
                        } else if (last_raw_pts != AV_NOPTS_VALUE) {
                            norm_pts_90k += 6006;
                        }
                        if (raw_pts != AV_NOPTS_VALUE) last_raw_pts = raw_pts;

                        int cur_mode = interp_mode.load();
                        int target_fps = (cur_mode == MEDIA_INTERP_30FPS) ? 30 :
                                         (cur_mode == MEDIA_INTERP_60FPS) ? 60 : 0;

                        if (cur_mode != last_interp_mode) {
                            last_interp_mode = cur_mode;
                            interp.destroy();
                            clear_video_queue();
                        }

                        if (target_fps > 0 && interp.ensure(frame->width, frame->height, static_cast<AVPixelFormat>(frame->format), target_fps)) {
                            frame->pts = norm_pts_90k;
                            if (av_buffersrc_add_frame_flags(interp.src_ctx, frame, AV_BUFFERSRC_FLAG_KEEP_REF) >= 0) {
                                while (av_buffersink_get_frame(interp.sink_ctx, filt_frame) >= 0) {
                                    double out_pts = 0.0;
                                    if (filt_frame->pts != AV_NOPTS_VALUE) {
                                        AVRational tb = av_buffersink_get_time_base(interp.sink_ctx);
                                        out_pts = static_cast<double>(filt_frame->pts) * av_q2d(tb);
                                    }
                                    emit_frame_to_queue(filt_frame, sws, sws_w, sws_h, sws_fmt, out_pts, my_gen);
                                    av_frame_unref(filt_frame);
                                }
                            }
                        } else {
                            double out_pts = static_cast<double>(norm_pts_90k) / 90000.0;
                            emit_frame_to_queue(frame, sws, sws_w, sws_h, sws_fmt, out_pts, my_gen);
                        }
                    }
                }
            } else if (a_dec && pkt->stream_index == a_idx) {
                if (avcodec_send_packet(a_dec, pkt) >= 0) {
                    while (avcodec_receive_frame(a_dec, frame) == 0) {
                        if (!swr) {
                            AVChannelLayout out_layout{};
                            av_channel_layout_default(&out_layout, 2);
                            AVChannelLayout in_layout{};
                            if (av_channel_layout_copy(&in_layout, &frame->ch_layout) < 0 || in_layout.nb_channels <= 0) {
                                av_channel_layout_default(&in_layout, std::max(1, a_dec->ch_layout.nb_channels));
                            }
                            SwrContext *tmp = nullptr;
                            if (swr_alloc_set_opts2(
                                    &tmp,
                                    &out_layout, AV_SAMPLE_FMT_FLT, 48000,
                                    &in_layout, static_cast<AVSampleFormat>(frame->format), frame->sample_rate,
                                    0, nullptr) == 0 && tmp && swr_init(tmp) == 0) {
                                swr = tmp;
                            } else {
                                if (tmp) swr_free(&tmp);
                            }
                            av_channel_layout_uninit(&out_layout);
                            av_channel_layout_uninit(&in_layout);
                        }

                        if (swr) {
                            int out_cap = static_cast<int>(swr_get_out_samples(swr, frame->nb_samples));
                            if (out_cap <= 0) out_cap = frame->nb_samples * 2 + 256;
                            if (static_cast<size_t>(out_cap * 2) > audio_out_buf.size()) {
                                audio_out_buf.resize(static_cast<size_t>(out_cap * 2));
                            }
                            uint8_t *out_ptr[1] = {reinterpret_cast<uint8_t *>(audio_out_buf.data())};
                            int converted = swr_convert(
                                swr, out_ptr, out_cap,
                                const_cast<const uint8_t **>(frame->extended_data), frame->nb_samples
                            );
                            if (converted > 0) {
                                double pts_sec = 0.0;
                                if (frame->best_effort_timestamp != AV_NOPTS_VALUE) {
                                    pts_sec = frame->best_effort_timestamp * av_q2d(fmt->streams[a_idx]->time_base);
                                    shared_audio_pts.store(pts_sec);
                                }
                                last_audio_pts.store(pts_sec);
                                audio_frames_decoded.fetch_add(static_cast<uint64_t>(converted));
                                if (audio_cb && !stop_flag.load() && gen.load() == my_gen) {
                                    audio_cb(audio_out_buf.data(), converted, pts_sec, userdata);
                                }
                            }
                        }
                    }
                }
            }

            av_packet_unref(pkt);
        }

        interp.destroy();
        av_frame_free(&filt_frame);
        av_frame_free(&frame);
        av_packet_free(&pkt);
        sws_freeContext(sws);
        swr_free(&swr);
        avcodec_free_context(&v_dec);
        avcodec_free_context(&a_dec);
        avformat_close_input(&fmt);
        avio_context_free(&avio);
    }
};

extern "C" {

MediaPlayer *media_player_create(void) {
    av_log_set_level(AV_LOG_QUIET);
    return new MediaPlayer();
}

void media_player_destroy(MediaPlayer *mp) {
    if (!mp) return;
    media_player_stop(mp);
    delete mp;
}

void media_player_push_ts(MediaPlayer *mp, const uint8_t *data, size_t len) {
    if (!mp || !data || len == 0) return;
    mp->ring.push(data, len);
}

void media_player_reset(MediaPlayer *mp) {
    if (!mp) return;
    mp->gen.fetch_add(1);
    mp->ring.clear();
    mp->clear_video_queue();
    mp->has_video.store(false);
    mp->has_audio.store(false);
    mp->video_width.store(0);
    mp->video_height.store(0);
    mp->video_frames_decoded.store(0);
    mp->audio_frames_decoded.store(0);
    mp->output_fps.store(0.0);
}

void media_player_set_interp_mode(MediaPlayer *mp, MediaInterpMode mode) {
    if (!mp) return;
    mp->interp_mode.store(static_cast<int>(mode));
}

int media_player_start(
    MediaPlayer *mp,
    MediaVideoCallback video_cb,
    MediaAudioCallback audio_cb,
    void *userdata
) {
    if (!mp) return -1;
    media_player_stop(mp);
    mp->video_cb = video_cb;
    mp->audio_cb = audio_cb;
    mp->userdata = userdata;
    mp->stop_flag.store(false);
    mp->playing.store(true);
    mp->gen.fetch_add(1);
    mp->worker = std::thread([mp]() { mp->run_loop(); });
    mp->presenter = std::thread([mp]() { mp->presenter_loop(); });
    return 0;
}

void media_player_stop(MediaPlayer *mp) {
    if (!mp) return;
    mp->stop_flag.store(true);
    mp->gen.fetch_add(1);
    mp->ring.wake();
    mp->clear_video_queue();
    if (mp->worker.joinable()) {
        mp->worker.join();
    }
    if (mp->presenter.joinable()) {
        mp->presenter.join();
    }
    mp->playing.store(false);
    mp->video_cb = nullptr;
    mp->audio_cb = nullptr;
    mp->userdata = nullptr;
}

void media_player_get_stats(MediaPlayer *mp, MediaPlayerStats *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!mp) return;
    out->playing = mp->playing.load();
    out->has_video = mp->has_video.load();
    out->has_audio = mp->has_audio.load();
    out->video_width = mp->video_width.load();
    out->video_height = mp->video_height.load();
    out->video_frames_decoded = mp->video_frames_decoded.load();
    out->audio_frames_decoded = mp->audio_frames_decoded.load();
    out->bytes_buffered = mp->ring.size();
    out->last_video_pts = mp->last_video_pts.load();
    out->last_audio_pts = mp->last_audio_pts.load();
    out->output_fps = mp->output_fps.load();
}

} // extern "C"
