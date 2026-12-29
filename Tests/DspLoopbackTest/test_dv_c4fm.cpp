#include "../../Sources/CIsdbtDemod/include/dv_c4fm_demod.h"
#include "../../Sources/CIsdbtDemod/include/mbe_loader.h"

#include <array>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

constexpr double TWO_PI = 6.28318530717958647692;
constexpr double FS = 2048000.0;
constexpr double IF_HZ = 250000.0;
constexpr double BAUD = 4800.0;

constexpr uint16_t GOLAY_P[12] = {
    0x8ED, 0x1BB, 0x375, 0x6E9,
    0xFD1, 0xF83, 0xF05, 0xE09,
    0xC11, 0x823, 0x047, 0x08F
};

constexpr uint8_t YSF_WHITENING[20] = {
    0x93, 0xD7, 0x51, 0x21, 0x9C, 0x2F, 0x6C, 0xD0,
    0xEF, 0x0F, 0xF8, 0x3D, 0xF1, 0x73, 0x20, 0x94,
    0xED, 0x1E, 0x7C, 0xD8
};

uint16_t dstar_crc16(const uint8_t *data, size_t len) {
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        for (int b = 0; b < 8; ++b)
            crc = (crc & 1u) ? static_cast<uint16_t>((crc >> 1) ^ 0x8408u) : static_cast<uint16_t>(crc >> 1);
    }
    return static_cast<uint16_t>(crc ^ 0xFFFFu);
}

uint16_t ysf_crc16(const uint8_t *data, size_t len) {
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= static_cast<uint16_t>(data[i]) << 8;
        for (int b = 0; b < 8; ++b)
            crc = (crc & 0x8000u) ? static_cast<uint16_t>((crc << 1) ^ 0x1021u) : static_cast<uint16_t>(crc << 1);
    }
    return static_cast<uint16_t>(crc ^ 0xFFFFu);
}

uint32_t golay24_encode(uint16_t data12) {
    uint16_t p = 0;
    for (int i = 0; i < 12; ++i)
        if (data12 & (1u << (11 - i))) p ^= GOLAY_P[i];
    return (static_cast<uint32_t>(data12 & 0xFFFu) << 12) | p;
}

std::vector<uint8_t> conv_encode_ysf(const std::vector<uint8_t> &bytes, int data_bits) {
    std::vector<uint8_t> out;
    int total_steps = data_bits + 4;
    out.reserve(static_cast<size_t>(total_steps * 2));
    int reg = 0;
    for (int t = 0; t < total_steps; ++t) {
        int b = 0;
        if (t < data_bits) b = (bytes[static_cast<size_t>(t / 8)] >> (7 - (t % 8))) & 1;
        reg = ((reg << 1) | b) & 0x1F;
        out.push_back(static_cast<uint8_t>(__builtin_popcount(static_cast<unsigned>(reg & 0x19)) & 1));
        out.push_back(static_cast<uint8_t>(__builtin_popcount(static_cast<unsigned>(reg & 0x17)) & 1));
    }
    return out;
}

void append_fm_iq(std::vector<uint8_t> &iq, double &phase, const std::vector<double> &freq_per_symbol, double sps) {
    double acc = 0.0;
    for (double dev_hz : freq_per_symbol) {
        double next = acc + sps;
        int n = static_cast<int>(next) - static_cast<int>(acc);
        acc = next;
        double dphase = TWO_PI * (IF_HZ + dev_hz) / FS;
        for (int i = 0; i < n; ++i) {
            phase += dphase;
            if (phase > TWO_PI) phase -= TWO_PI;
            float re = 0.7f * static_cast<float>(std::cos(phase));
            float im = 0.7f * static_cast<float>(std::sin(phase));
            iq.push_back(static_cast<uint8_t>(std::max(0, std::min(255, static_cast<int>(re * 127.0f + 127.5f)))));
            iq.push_back(static_cast<uint8_t>(std::max(0, std::min(255, static_cast<int>(im * 127.0f + 127.5f)))));
        }
    }
}

std::vector<uint8_t> build_dstar_iq() {
    std::vector<uint8_t> bits;
    // 64-bit alternating preamble
    for (int i = 0; i < 64; ++i) bits.push_back(static_cast<uint8_t>(i & 1));
    // 15-bit frame sync: 0x7650 (MSB first)
    uint16_t fsync = 0x7650u;
    for (int b = 14; b >= 0; --b) bits.push_back(static_cast<uint8_t>((fsync >> b) & 1));

    // Build 41-byte radio header
    uint8_t hdr[41]{};
    std::memcpy(hdr + 3,  "JP1YXX G", 8);
    std::memcpy(hdr + 11, "JP1YXX B", 8);
    std::memcpy(hdr + 19, "CQCQCQ  ", 8);
    std::memcpy(hdr + 27, "JA1ABC  ", 8);
    std::memcpy(hdr + 35, "705 ", 4);
    uint16_t crc = dstar_crc16(hdr, 39);
    hdr[39] = static_cast<uint8_t>(crc & 0xFF);
    hdr[40] = static_cast<uint8_t>((crc >> 8) & 0xFF);

    // K=3 conv encode (328 data + 2 tail -> 660 coded bits)
    std::array<uint8_t, 660> coded{};
    int d1 = 0, d2 = 0;
    for (int t = 0; t < 330; ++t) {
        int b = (t < 328) ? ((hdr[t / 8] >> (t % 8)) & 1) : 0;
        int p1 = b ^ d1 ^ d2;
        int p2 = b ^ d2;
        coded[static_cast<size_t>(t * 2)] = static_cast<uint8_t>(p1);
        coded[static_cast<size_t>(t * 2 + 1)] = static_cast<uint8_t>(p2);
        d2 = d1; d1 = b;
    }
    // Interleave (24 rows)
    std::array<uint8_t, 660> il{};
    for (int i = 0; i < 660; ++i) {
        int r, c;
        if (i < 336) { r = i / 28; c = i % 28; }
        else { int k = i - 336; r = 12 + (k / 27); c = k % 27; }
        il[static_cast<size_t>(i)] = coded[static_cast<size_t>(c * 24 + r)];
    }
    // Scramble (x^7 + x^4 + 1 init 0x7F)
    uint8_t sr = 0x7Fu;
    for (int i = 0; i < 660; ++i) {
        uint8_t fb = static_cast<uint8_t>(((sr >> 6) ^ (sr >> 3)) & 1u);
        sr = static_cast<uint8_t>(((sr << 1) | fb) & 0x7Fu);
        bits.push_back(static_cast<uint8_t>(il[static_cast<size_t>(i)] ^ fb));
    }

    // 10 DV frames: frame 0 = sync, frames 1..8 = 20-byte text message "HELLO D-STAR DV!    "
    const char *msg = "HELLO D-STAR DV!    ";
    const uint8_t scr[3] = {0x70, 0x4F, 0x93};
    for (int f = 0; f < 10; ++f) {
        for (int v = 0; v < 72; ++v) bits.push_back(static_cast<uint8_t>((f + v) & 1));
        uint8_t s[3]{0x55, 0x2D, 0x16};
        if (f >= 1 && f <= 8) {
            int chunk = (f - 1) / 2;
            bool second = ((f - 1) % 2) == 1;
            uint8_t mini[6];
            mini[0] = static_cast<uint8_t>(0x40 | chunk);
            std::memcpy(mini + 1, msg + chunk * 5, 5);
            for (int i = 0; i < 3; ++i) s[i] = mini[(second ? 3 : 0) + i] ^ scr[i];
        } else if (f == 9) {
            for (int i = 0; i < 3; ++i) s[i] = 0x66 ^ scr[i];
        }
        for (int bi = 0; bi < 3; ++bi)
            for (int b = 0; b < 8; ++b)
                bits.push_back(static_cast<uint8_t>((s[bi] >> b) & 1));
    }
    // Flush bits
    for (int i = 0; i < 200; ++i) bits.push_back(static_cast<uint8_t>(i & 1));

    std::vector<double> devs;
    devs.reserve(bits.size());
    for (uint8_t b : bits) devs.push_back(b ? 1200.0 : -1200.0);
    std::vector<uint8_t> iq;
    double phase = 0.0;
    append_fm_iq(iq, phase, devs, FS / BAUD);
    return iq;
}

std::vector<uint8_t> build_ysf_iq() {
    std::vector<uint8_t> bits;
    // Warm-up alternating +/-3 dibits
    for (int i = 0; i < 40; ++i) {
        bits.push_back(i & 1 ? 0 : 1);
        bits.push_back(1);
    }

    auto append_frame = [&](uint8_t fn, const char *dch_ascii) {
        // 40-bit sync 0xD471C9634D
        uint64_t sync = 0xD471C9634DULL;
        for (int b = 39; b >= 0; --b) bits.push_back(static_cast<uint8_t>((sync >> b) & 1));

        // FICH (FI=1 comm, CM=0 group, FN=fn, FT=5, DT=2 DN/V/D2, SQ=12)
        uint8_t fich[6]{};
        fich[0] = static_cast<uint8_t>((1 << 6) | (2 << 4) | (0 << 2));
        fich[1] = static_cast<uint8_t>((fn << 3) | 5);
        fich[2] = 0x02; // DT=2
        fich[3] = 12;   // DG-ID 12
        uint16_t fcrc = ysf_crc16(fich, 4);
        fich[4] = static_cast<uint8_t>((fcrc >> 8) & 0xFF);
        fich[5] = static_cast<uint8_t>(fcrc & 0xFF);

        // 4 x Golay(24,12) -> 12 bytes
        uint8_t gbytes[12]{};
        for (int g = 0; g < 4; ++g) {
            uint16_t d12 = 0;
            for (int b = 0; b < 12; ++b) {
                int pos = g * 12 + b;
                if ((fich[pos / 8] >> (7 - (pos % 8))) & 1) d12 |= static_cast<uint16_t>(1u << (11 - b));
            }
            uint32_t cw = golay24_encode(d12);
            gbytes[g * 3] = static_cast<uint8_t>((cw >> 16) & 0xFF);
            gbytes[g * 3 + 1] = static_cast<uint8_t>((cw >> 8) & 0xFF);
            gbytes[g * 3 + 2] = static_cast<uint8_t>(cw & 0xFF);
        }
        auto f_coded = conv_encode_ysf(std::vector<uint8_t>(gbytes, gbytes + 12), 96);
        assert(f_coded.size() == 200);
        // Interleave 20 x 10 (tx[c*20 + r] = coded[r*10 + c])
        std::array<uint8_t, 200> f_il{};
        for (int r = 0; r < 20; ++r)
            for (int c = 0; c < 10; ++c)
                f_il[static_cast<size_t>(c * 20 + r)] = f_coded[static_cast<size_t>(r * 10 + c)];
        bits.insert(bits.end(), f_il.begin(), f_il.end());

        // DCH (10 bytes ASCII padded, whitened, CRC-16, K=5 conv, 20x10 interleaved)
        uint8_t dch[12]{};
        std::memset(dch, ' ', 10);
        std::memcpy(dch, dch_ascii, std::min<size_t>(10, std::strlen(dch_ascii)));
        for (int i = 0; i < 10; ++i) dch[i] ^= YSF_WHITENING[i];
        uint16_t dcrc = ysf_crc16(dch, 10);
        dch[10] = static_cast<uint8_t>((dcrc >> 8) & 0xFF);
        dch[11] = static_cast<uint8_t>(dcrc & 0xFF);
        auto d_coded = conv_encode_ysf(std::vector<uint8_t>(dch, dch + 12), 96);
        std::array<uint8_t, 200> d_il{};
        for (int r = 0; r < 20; ++r)
            for (int c = 0; c < 10; ++c)
                d_il[static_cast<size_t>(c * 20 + r)] = d_coded[static_cast<size_t>(r * 10 + c)];

        // 5 subframes of 40-bit DCH + 104-bit VCH
        for (int s = 0; s < 5; ++s) {
            bits.insert(bits.end(), d_il.begin() + s * 40, d_il.begin() + (s + 1) * 40);
            uint8_t vch[104]{};
            for (int i = 0; i < 104; ++i) {
                uint8_t bit = static_cast<uint8_t>((i + s) & 1);
                uint8_t w = (YSF_WHITENING[i / 8] >> (7 - (i % 8))) & 1u;
                vch[i] = static_cast<uint8_t>(bit ^ w);
            }
            for (int c = 0; c < 4; ++c)
                for (int r = 0; r < 26; ++r)
                    bits.push_back(vch[r * 4 + c]);
        }
    };

    append_frame(0, "ALL");
    append_frame(1, "JK1XYZ");
    append_frame(2, "JP1YSF");
    append_frame(3, "JP1YSF");
    // Padding
    for (int i = 0; i < 80; ++i) {
        bits.push_back(i & 1 ? 0 : 1);
        bits.push_back(1);
    }

    // Map dibits: 01 -> +3, 00 -> +1, 10 -> -1, 11 -> -3 (unit_dev = 648 Hz)
    std::vector<double> devs;
    for (size_t i = 0; i + 1 < bits.size(); i += 2) {
        int dibit = (bits[i] << 1) | bits[i + 1];
        double sym = (dibit == 1) ? 3.0 : (dibit == 0) ? 1.0 : (dibit == 2) ? -1.0 : -3.0;
        devs.push_back(sym * 648.0);
    }
    std::vector<uint8_t> iq;
    double phase = 0.0;
    append_fm_iq(iq, phase, devs, FS / BAUD);
    return iq;
}

std::vector<uint8_t> build_analog_nfm_iq() {
    std::vector<uint8_t> iq;
    int n = static_cast<int>(FS * 0.4);
    double phase = 0.0;
    for (int i = 0; i < n; ++i) {
        double t = static_cast<double>(i) / FS;
        double dev = 2500.0 * std::sin(TWO_PI * 1000.0 * t);
        phase += TWO_PI * (IF_HZ + dev) / FS;
        if (phase > TWO_PI) phase -= TWO_PI;
        float re = 0.7f * static_cast<float>(std::cos(phase));
        float im = 0.7f * static_cast<float>(std::sin(phase));
        iq.push_back(static_cast<uint8_t>(re * 127.0f + 127.5f));
        iq.push_back(static_cast<uint8_t>(im * 127.0f + 127.5f));
    }
    return iq;
}

struct Capture {
    int hdr_ok = 0;
    std::string my_call, my_ext, your_call, rpt1, rpt2, msg;
    int ysf_ok = 0;
    std::string ysf_src, ysf_dest, ysf_downlink;
    int ysf_dg_id = -1;
    int ysf_dt = -1;
    int audio_frames = 0;
};

} // namespace

int main() {
    auto *ctx = dv_c4fm_demod_create();
    Capture cap;

    auto set_cbs = [&]() {
        dv_c4fm_demod_set_callbacks(
            ctx,
            [](const float *, int frames, void *ud) {
                static_cast<Capture *>(ud)->audio_frames += frames;
            },
            [](const DprsHeaderInfo *hdr, void *ud) {
                auto *c = static_cast<Capture *>(ud);
                c->hdr_ok++;
                c->my_call = hdr->my_call;
                c->my_ext = hdr->my_ext;
                c->your_call = hdr->your_call;
                c->rpt1 = hdr->rpt1;
                c->rpt2 = hdr->rpt2;
            },
            [](int kind, const uint8_t *data, int len, void *ud) {
                auto *c = static_cast<Capture *>(ud);
                if (kind == 1) c->msg.assign(reinterpret_cast<const char *>(data), static_cast<size_t>(len));
            },
            [](const YsfFrameInfo *info, void *ud) {
                auto *c = static_cast<Capture *>(ud);
                c->ysf_ok++;
                c->ysf_dt = info->dt;
                c->ysf_dg_id = info->dg_id;
                if (info->src[0]) c->ysf_src = info->src;
                if (info->dest[0]) c->ysf_dest = info->dest;
                if (info->downlink[0]) c->ysf_downlink = info->downlink;
            },
            &cap
        );
    };

    // Test 1: D-STAR DV in AUTO mode (no libmbe)
    dv_c4fm_demod_configure(ctx, FS, IF_HZ, DV_C4FM_MODE_AUTO);
    set_cbs();
    auto dv_iq = build_dstar_iq();
    dv_c4fm_demod_feed_iq_u8(ctx, dv_iq.data(), dv_iq.size());
    DvC4fmStatus st{};
    dv_c4fm_demod_get_status(ctx, &st);
    bool t1 = (st.detected_mode == 1) && (cap.hdr_ok >= 1) &&
              (cap.my_call == "JA1ABC") && (cap.my_ext == "705") &&
              (cap.your_call == "CQCQCQ") && (cap.rpt1 == "JP1YXX B") &&
              (cap.rpt2 == "JP1YXX G") && (cap.msg.find("HELLO D-STAR DV!") == 0) &&
              (st.dv_voice_frames >= 8);
    std::printf("TEST1_DV=%s mode=%d hdr=%d my=%s/%s your=%s rpt1=%s rpt2=%s msg='%s' vf=%llu\n",
                t1 ? "PASS" : "FAIL", st.detected_mode, cap.hdr_ok,
                cap.my_call.c_str(), cap.my_ext.c_str(), cap.your_call.c_str(),
                cap.rpt1.c_str(), cap.rpt2.c_str(), cap.msg.c_str(),
                static_cast<unsigned long long>(st.dv_voice_frames));

    // Test 2: C4FM (YSF) in AUTO mode (no libmbe)
    cap = Capture{};
    dv_c4fm_demod_configure(ctx, FS, IF_HZ, DV_C4FM_MODE_AUTO);
    set_cbs();
    auto ysf_iq = build_ysf_iq();
    dv_c4fm_demod_feed_iq_u8(ctx, ysf_iq.data(), ysf_iq.size());
    dv_c4fm_demod_get_status(ctx, &st);
    bool t2 = (st.detected_mode == 2) && (st.ysf_fich_ok >= 3) &&
              (cap.ysf_dt == 2) && (cap.ysf_dg_id == 12) &&
              (cap.ysf_src == "JK1XYZ") && (cap.ysf_dest == "ALL") &&
              (cap.ysf_downlink == "JP1YSF") && (st.ysf_voice_frames >= 15);
    std::printf("TEST2_C4FM=%s mode=%d fich=%llu dt=%d dgid=%d src=%s dest=%s dl=%s vf=%llu\n",
                t2 ? "PASS" : "FAIL", st.detected_mode,
                static_cast<unsigned long long>(st.ysf_fich_ok),
                cap.ysf_dt, cap.ysf_dg_id,
                cap.ysf_src.c_str(), cap.ysf_dest.c_str(), cap.ysf_downlink.c_str(),
                static_cast<unsigned long long>(st.ysf_voice_frames));

    // Test 3: Analog NFM in AUTO mode -> must stay mode 0 (Analog)
    cap = Capture{};
    dv_c4fm_demod_configure(ctx, FS, IF_HZ, DV_C4FM_MODE_AUTO);
    set_cbs();
    auto nfm_iq = build_analog_nfm_iq();
    dv_c4fm_demod_feed_iq_u8(ctx, nfm_iq.data(), nfm_iq.size());
    dv_c4fm_demod_get_status(ctx, &st);
    bool t3 = (st.detected_mode == 0) && (cap.hdr_ok == 0) && (st.ysf_fich_ok == 0);
    std::printf("TEST3_ANALOG=%s mode=%d hdr=%d fich=%llu\n",
                t3 ? "PASS" : "FAIL", st.detected_mode, cap.hdr_ok,
                static_cast<unsigned long long>(st.ysf_fich_ok));

    // Test 4: Mock libmbe.dylib via SDRMASTER_MBELIB_PATH (if env set)
    bool t4 = true;
    if (const char *mp = std::getenv("SDRMASTER_MBELIB_PATH")) {
        bool ok = mbe_loader_reload();
        char pbuf[256]{}, vbuf[128]{};
        mbe_loader_get_info(pbuf, sizeof(pbuf), vbuf, sizeof(vbuf));

        cap = Capture{};
        dv_c4fm_demod_configure(ctx, FS, IF_HZ, DV_C4FM_MODE_DV);
        set_cbs();
        dv_c4fm_demod_feed_iq_u8(ctx, dv_iq.data(), dv_iq.size());
        int dv_audio = cap.audio_frames;

        cap = Capture{};
        dv_c4fm_demod_configure(ctx, FS, IF_HZ, DV_C4FM_MODE_C4FM);
        set_cbs();
        dv_c4fm_demod_feed_iq_u8(ctx, ysf_iq.data(), ysf_iq.size());
        int ysf_audio = cap.audio_frames;

        t4 = ok && (dv_audio > 0) && (ysf_audio > 0);
        std::printf("TEST4_MOCK_MBE=%s loaded=%d ver='%s' dv_audio=%d ysf_audio=%d path=%s\n",
                    t4 ? "PASS" : "FAIL", ok ? 1 : 0, vbuf, dv_audio, ysf_audio, mp);
    }

    dv_c4fm_demod_destroy(ctx);
    return (t1 && t2 && t3 && t4) ? 0 : 1;
}
