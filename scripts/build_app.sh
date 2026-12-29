#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${ROOT_DIR}/build/SDR-Master.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"

# Generate a sharp anti-aliased SDR-Master radar + spectrum + RF wave icon (.icns)
# Done BEFORE `swift build` so Package.swift can bundle Sources/SDRMasterApp/Resources/AppIcon.icns.
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "${ICON_TMP}"' EXIT
BASE_PNG="${ICON_TMP}/icon_1024.png"
SRC_ICON="${ROOT_DIR}/Sources/SDRMasterApp/Resources/AppIcon.icns"

echo "==> Generating AppIcon.icns..."
python3 - "${BASE_PNG}" <<'PY'
import sys, struct, zlib, math

out_path = sys.argv[1]
W = H = 1024

def write_png(path, w, h, rows):
    def chunk(tag, data):
        c = tag + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    raw = b"".join(b"\x00" + r for r in rows)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", ihdr))
        f.write(chunk(b"IDAT", zlib.compress(raw, 6)))
        f.write(chunk(b"IEND", b""))

def smoothstep(e0, e1, x):
    t = max(0.0, min(1.0, (x - e0) / (e1 - e0)))
    return t * t * (3.0 - 2.0 * t)

def blend_rgb(r, g, b, tr, tg, tb, a):
    if a <= 0.0:
        return r, g, b
    if a >= 1.0:
        return float(tr), float(tg), float(tb)
    return r * (1.0 - a) + tr * a, g * (1.0 - a) + tg * a, b * (1.0 - a) + tb * a

def rounded_rect_sdf(x, y, cx, cy, hw, hh, rad):
    dx = abs(x - cx) - hw + rad
    dy = abs(y - cy) - hh + rad
    return math.hypot(max(dx, 0.0), max(dy, 0.0)) + min(max(dx, dy), 0.0) - rad

rows = []
cx = cy = 512.0
for y in range(H):
    row = bytearray(W * 4)
    ty = y / (H - 1)
    for x in range(W):
        tx = x / (W - 1)
        d = rounded_rect_sdf(x, y, cx, cy, 420.0, 420.0, 190.0)
        if d > 1.5:
            continue
        alpha = max(0.0, min(1.0, 1.5 - d))

        # Deep space navy to electric teal gradient
        r = 10.0 + 18.0 * tx + 8.0 * ty
        g = 20.0 + 52.0 * (1.0 - ty) + 28.0 * tx
        b = 48.0 + 90.0 * (1.0 - ty) + 45.0 * tx

        dx = x - cx
        dy = y - cy
        dist = math.hypot(dx, dy)
        ang = math.atan2(dy, dx)

        # Subtle radar sweep sector (upper-right quadrant) with smooth outer edge
        sweep_ang = -0.55
        da = (ang - sweep_ang + math.pi * 3.0) % (math.pi * 2.0) - math.pi
        if -1.05 < da < 0.02 and dist < 322.0:
            edge_fade = 1.0 - smoothstep(318.0, 322.0, dist)
            lead_fade = 1.0 - smoothstep(-0.01, 0.015, da)
            intensity = (1.0 + max(-1.05, da) / 1.05) * 0.42 * edge_fade * lead_fade
            r = r + 40.0 * intensity
            g = g + 230.0 * intensity
            b = b + 205.0 * intensity

        # Concentric radar rings (anti-aliased)
        for ring_r, ring_a in ((110.0, 0.36), (215.0, 0.38), (320.0, 0.72)):
            rd = abs(dist - ring_r)
            if rd < 6.0:
                cov = (1.0 - smoothstep(3.2, 5.2, rd)) * ring_a
                r, g, b = blend_rgb(r, g, b, 98.0, 238.0, 226.0, cov)

        # Crosshair lines (anti-aliased)
        if dist < 321.0:
            clip = 1.0 - smoothstep(317.0, 321.0, dist)
            cd = min(abs(dx), abs(dy))
            if cd < 3.0:
                cov = (1.0 - smoothstep(1.2, 2.6, cd)) * 0.28 * clip
                r, g, b = blend_rgb(r, g, b, 80.0, 215.0, 220.0, cov)

        # Spectrum RF wave across center (true perpendicular distance for uniform thickness)
        if abs(dx) < 312.0:
            end_fade = 1.0 - smoothstep(288.0, 310.0, abs(dx))
            wave_env = math.exp(-(dx / 230.0) ** 2)
            denv_dx = wave_env * (-2.0 * dx / (230.0 ** 2))
            s_term = math.sin(dx * 0.038) * 95.0 + math.cos(dx * 0.015) * 28.0
            ds_dx = math.cos(dx * 0.038) * 95.0 * 0.038 - math.sin(dx * 0.015) * 28.0 * 0.015
            wave_y = cy + s_term * wave_env
            dwave_dx = ds_dx * wave_env + s_term * denv_dx
            wave_dist = abs(y - wave_y) / math.hypot(1.0, dwave_dx)

            if wave_dist < 26.0:
                glow = (1.0 - smoothstep(8.0, 26.0, wave_dist)) * 0.45 * end_fade
                r = r + 30.0 * glow
                g = g + 135.0 * glow
                b = b + 125.0 * glow
            if wave_dist < 12.5:
                core = (1.0 - smoothstep(8.5, 11.5, wave_dist)) * end_fade
                r, g, b = blend_rgb(r, g, b, 76.0, 248.0, 226.0, core)

        # Radar target blips (anti-aliased core + soft halo)
        for bx, by, br, col in (
            (635.0, 355.0, 18.0, (255.0, 195.0, 65.0)),
            (375.0, 405.0, 13.0, (95.0, 245.0, 155.0)),
            (600.0, 625.0, 12.0, (125.0, 195.0, 255.0)),
        ):
            bd = math.hypot(x - bx, y - by)
            if bd < br + 16.0:
                halo = (1.0 - smoothstep(br, br + 15.0, bd)) * 0.42
                r, g, b = blend_rgb(r, g, b, col[0], col[1], col[2], halo)
            if bd < br + 1.5:
                core = 1.0 - smoothstep(br - 1.2, br + 1.2, bd)
                r, g, b = blend_rgb(r, g, b, col[0], col[1], col[2], core)

        # Subtle inner border highlight on squircle edge
        if -4.5 < d < 0.5:
            rim = (1.0 - smoothstep(0.0, 3.0, abs(d + 1.2))) * 0.16 * (1.0 - ty * 0.65)
            r, g, b = blend_rgb(r, g, b, 170.0, 235.0, 255.0, rim)

        row[4*x] = int(max(0.0, min(255.0, round(r))))
        row[4*x + 1] = int(max(0.0, min(255.0, round(g))))
        row[4*x + 2] = int(max(0.0, min(255.0, round(b))))
        row[4*x + 3] = int(max(0.0, min(255.0, round(alpha * 255.0))))
    rows.append(bytes(row))

write_png(out_path, W, H, rows)
PY

ICONSET_DIR="${ICON_TMP}/AppIcon.iconset"
mkdir -p "${ICONSET_DIR}" "$(dirname "${SRC_ICON}")"
for sz in 16 32 128 256 512; do
    sips -z "${sz}" "${sz}" "${BASE_PNG}" --out "${ICONSET_DIR}/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "${sz2}" "${sz2}" "${BASE_PNG}" --out "${ICONSET_DIR}/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "${ICONSET_DIR}" -o "${SRC_ICON}"

echo "==> Building SDRMasterApp (release)..."
swift build -c release --product SDRMasterApp

BIN_SRC="${ROOT_DIR}/.build/release/SDRMasterApp"
if [[ ! -x "${BIN_SRC}" ]]; then
    echo "ERROR: Built binary not found at ${BIN_SRC}"
    exit 1
fi

echo "==> Assembling ${APP_DIR}..."
rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}/Licenses"
cp "${BIN_SRC}" "${MACOS_DIR}/SDR-Master"
chmod +x "${MACOS_DIR}/SDR-Master"

# Bundle GPL-3.0 and vendored third-party license texts
cp "${ROOT_DIR}/LICENSE" "${RESOURCES_DIR}/Licenses/GPL-3.0-LICENSE.txt"
cp "${ROOT_DIR}/Sources/CIsdbtDemod/ft8_lib/LICENSE" "${RESOURCES_DIR}/Licenses/FT8_LIB-MIT-LICENSE.txt"

# Bundle offline Natural Earth 1:50m land coastline dataset (Public Domain)
cp "${ROOT_DIR}/Sources/SDRMasterApp/Resources/ne_50m_land.bin" "${RESOURCES_DIR}/ne_50m_land.bin"
cat > "${RESOURCES_DIR}/Licenses/NATURAL_EARTH-PUBLIC-DOMAIN.txt" <<'NE'
Made with Natural Earth. Free vector and raster map data @ naturalearthdata.com.

Dataset: ne_50m_land (1:50m Physical Vectors - Land)
License: Public Domain
https://www.naturalearthdata.com/about/terms-of-use/
NE

# Ensure rpaths point to Homebrew libs cleanly (Apple Silicon & Intel)
BREW_PREFIX="$(brew --prefix 2>/dev/null || ([ -d /opt/homebrew ] && echo /opt/homebrew || echo /usr/local))"
install_name_tool -add_rpath "${BREW_PREFIX}/opt/librtlsdr/lib" "${MACOS_DIR}/SDR-Master" 2>/dev/null || true
install_name_tool -add_rpath "${BREW_PREFIX}/opt/ffmpeg/lib" "${MACOS_DIR}/SDR-Master" 2>/dev/null || true

# Install generated AppIcon.icns into app bundle Resources
cp "${SRC_ICON}" "${RESOURCES_DIR}/AppIcon.icns"

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ja</string>
    <key>CFBundleDisplayName</key>
    <string>SDR-Master</string>
    <key>CFBundleExecutable</key>
    <string>SDR-Master</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundleIdentifier</key>
    <string>com.sdrmaster.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SDR-Master</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSLocationUsageDescription</key>
    <string>APRS・D-PRS・ADS-B・AIS・FT8・WSPR のレーダー中心および各局までの距離計算のために現在地を使用します。</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>APRS・D-PRS・ADS-B・AIS・FT8・WSPR のレーダー中心および各局までの距離計算のために現在地を使用します。</string>
    <key>NSHumanReadableCopyright</key>
    <string>GPL-3.0-or-later (Includes ft8_lib under MIT License; Natural Earth Public Domain map data)</string>
</dict>
</plist>
PLIST

# Ad-hoc codesign for smooth macOS launch
codesign --force --deep --sign - "${APP_DIR}" 2>/dev/null || true

# Refresh Finder & LaunchServices icon registration
touch "${APP_DIR}"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${APP_DIR}" 2>/dev/null || true

echo "==> Done: ${APP_DIR}"
echo "==> Dynamic libraries:"
otool -L "${MACOS_DIR}/SDR-Master"
