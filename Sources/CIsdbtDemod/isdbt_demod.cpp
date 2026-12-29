#include "dsp_internal.hpp"
#include "include/isdbt_demod.h"

#include <cstring>
#include <mutex>
#include <vector>

struct IsdbtDemodContext {
    std::mutex mutex;
    isdbt::OfdmSync ofdm;
    isdbt::TmccDecoder tmcc;
    isdbt::FecChain fec;
    std::vector<isdbt::Complex> conv_buf;
    IsdbtTsCallback ts_cb = nullptr;
    void *ts_ud = nullptr;

    void on_symbol(const isdbt::OfdmSymbol &sym) {
        bool frame_end = tmcc.process_symbol(sym.tmcc_raw.data(), sym.tmcc_csi.data());
        const auto &tp = tmcc.params();
        if (tp.locked) {
            fec.configure(tp.mod_bits, tp.code_rate_idx, tp.time_interleaving);
            fec.process_symbol(sym, tp.sym_in_frame == 0);
        }
        (void)frame_end;
    }
};

extern "C" {

IsdbtDemodContext *isdbt_demod_create(void) {
    auto *ctx = new IsdbtDemodContext();
    ctx->conv_buf.reserve(65536);
    return ctx;
}

void isdbt_demod_destroy(IsdbtDemodContext *ctx) {
    delete ctx;
}

void isdbt_demod_reset(IsdbtDemodContext *ctx) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->ofdm.reset();
    ctx->tmcc.reset();
    ctx->fec.reset();
}

void isdbt_demod_configure_input(IsdbtDemodContext *ctx, double sample_rate_hz, double if_freq_hz) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->ofdm.configure_input(sample_rate_hz, if_freq_hz);
    ctx->tmcc.reset();
    ctx->fec.reset();
}

void isdbt_demod_set_invert_iq(IsdbtDemodContext *ctx, bool invert) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->ofdm.set_invert_iq(invert);
}

void isdbt_demod_set_ts_callback(IsdbtDemodContext *ctx, IsdbtTsCallback cb, void *userdata) {
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->ts_cb = cb;
    ctx->ts_ud = userdata;
    ctx->fec.set_ts_callback(cb, userdata);
}

void isdbt_demod_feed_iq_u8(IsdbtDemodContext *ctx, const uint8_t *iq, size_t byte_len) {
    if (!ctx || !iq || byte_len < 2) return;
    size_t n = byte_len / 2;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (ctx->conv_buf.size() < n) {
        ctx->conv_buf.resize(n);
    }
    constexpr float SCALE = 1.0f / 127.5f;
    for (size_t i = 0; i < n; ++i) {
        float re = (static_cast<float>(iq[2 * i]) - 127.5f) * SCALE;
        float im = (static_cast<float>(iq[2 * i + 1]) - 127.5f) * SCALE;
        ctx->conv_buf[i] = isdbt::Complex(re, im);
    }
    ctx->ofdm.feed(ctx->conv_buf.data(), n, [ctx](const isdbt::OfdmSymbol &sym) {
        ctx->on_symbol(sym);
    });
}

void isdbt_demod_feed_iq_cf32(IsdbtDemodContext *ctx, const float *iq_interleaved, size_t complex_count) {
    if (!ctx || !iq_interleaved || complex_count == 0) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    const auto *samples = reinterpret_cast<const isdbt::Complex *>(iq_interleaved);
    ctx->ofdm.feed(samples, complex_count, [ctx](const isdbt::OfdmSymbol &sym) {
        ctx->on_symbol(sym);
    });
}

void isdbt_demod_get_status(IsdbtDemodContext *ctx, IsdbtStatus *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    if (!ctx) return;
    std::lock_guard<std::mutex> lock(ctx->mutex);
    out->ofdm_locked = ctx->ofdm.ofdm_locked();
    out->tmcc_locked = ctx->tmcc.params().locked;
    out->ts_locked = ctx->fec.ts_locked();
    out->snr_db = ctx->ofdm.snr_db();
    out->mer_db = ctx->ofdm.mer_db();
    out->cfo_hz = ctx->ofdm.cfo_hz();
    out->sco_ppm = ctx->ofdm.sco_ppm();
    out->signal_level_dbfs = ctx->ofdm.signal_level_dbfs();
    out->guard_interval_denom = ctx->ofdm.ofdm_locked() ? ctx->ofdm.guard_interval_denom() : 0;
    out->modulation = ctx->tmcc.params().modulation;
    out->code_rate_num = ctx->tmcc.params().code_rate_num;
    out->code_rate_den = ctx->tmcc.params().code_rate_den;
    out->time_interleaving = ctx->tmcc.params().time_interleaving;
    out->ews_flag = ctx->tmcc.params().ews_flag;
    out->partial_reception = ctx->tmcc.params().partial_reception;
    out->ts_packets = ctx->fec.ts_packets();
    out->rs_corrected_bytes = ctx->fec.rs_corrected_bytes();
    out->rs_uncorrectable = ctx->fec.rs_uncorrectable();
    out->ts_bitrate_kbps = ctx->fec.bitrate_kbps();
}

} // extern "C"
