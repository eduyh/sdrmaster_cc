#!/usr/bin/env python3
"""Convert Natural Earth ne_50m_land.geojson into compact SDRMAP01 binary.

Binary format (little-endian):
  Header (16 bytes):
    8B  magic = b"SDRMAP01"
    u32 detailRingCount
    u32 overviewRingCount
  Each ring (detail rings first, then overview rings):
    i16 minLat100, maxLat100, minLon100, maxLon100
    u32 pointCount
    pointCount * (i16 lat100, i16 lon100)
"""

import json
import math
import os
import struct
import sys


def clamp_int16(val: float, lo: int, hi: int) -> int:
    iv = int(round(val))
    if iv < lo:
        return lo
    if iv > hi:
        return hi
    return iv


def douglas_peucker(pts, tol: float):
    """Iterative Douglas-Peucker on (lon, lat) points with cos(lat) scaling."""
    n = len(pts)
    if n <= 2:
        return pts

    # Use average latitude for longitude scaling on this segment/ring
    avg_lat = sum(p[1] for p in pts) / n
    cos_lat = max(0.05, math.cos(math.radians(avg_lat)))
    scaled = [(p[0] * cos_lat, p[1]) for p in pts]

    keep = [False] * n
    keep[0] = True
    keep[n - 1] = True
    stack = [(0, n - 1)]
    tol_sq = tol * tol

    while stack:
        i0, i1 = stack.pop()
        if i1 - i0 <= 1:
            continue
        x0, y0 = scaled[i0]
        x1, y1 = scaled[i1]
        dx = x1 - x0
        dy = y1 - y0
        seg_len_sq = dx * dx + dy * dy

        max_d_sq = -1.0
        max_idx = -1
        for i in range(i0 + 1, i1):
            px, py = scaled[i]
            if seg_len_sq < 1e-18:
                d_sq = (px - x0) ** 2 + (py - y0) ** 2
            else:
                t = ((px - x0) * dx + (py - y0) * dy) / seg_len_sq
                if t < 0.0:
                    t = 0.0
                elif t > 1.0:
                    t = 1.0
                qx = x0 + t * dx
                qy = y0 + t * dy
                d_sq = (px - qx) ** 2 + (py - qy) ** 2
            if d_sq > max_d_sq:
                max_d_sq = d_sq
                max_idx = i

        if max_d_sq > tol_sq and max_idx != -1:
            keep[max_idx] = True
            stack.append((i0, max_idx))
            stack.append((max_idx, i1))

    return [pts[i] for i in range(n) if keep[i]]


def quantize_ring(pts):
    """Convert [(lon, lat), ...] to deduplicated [(lat100, lon100), ...]."""
    out = []
    for lon, lat in pts:
        la = clamp_int16(lat * 100.0, -9000, 9000)
        lo = clamp_int16(lon * 100.0, -18000, 18000)
        if not out or out[-1] != (la, lo):
            out.append((la, lo))
    if len(out) >= 2 and out[0] == out[-1]:
        out.pop()
    return out


def extract_outer_rings(geojson):
    rings = []
    for feat in geojson.get("features", []):
        geom = feat.get("geometry")
        if not geom:
            continue
        gtype = geom.get("type")
        coords = geom.get("coordinates", [])
        if gtype == "Polygon":
            if coords and len(coords[0]) >= 4:
                rings.append([(float(p[0]), float(p[1])) for p in coords[0]])
        elif gtype == "MultiPolygon":
            for poly in coords:
                if poly and len(poly[0]) >= 4:
                    rings.append([(float(p[0]), float(p[1])) for p in poly[0]])
    return rings


def encode_rings(raw_rings, tol: float, min_span_deg: float):
    encoded = []
    total_pts = 0
    for ring in raw_rings:
        lons = [p[0] for p in ring]
        lats = [p[1] for p in ring]
        d_lat = max(lats) - min(lats)
        d_lon = max(lons) - min(lons)
        if min_span_deg > 0.0 and max(d_lat, d_lon) < min_span_deg:
            continue
        simp = douglas_peucker(ring, tol)
        q = quantize_ring(simp)
        if len(q) < 3:
            continue
        min_lat = min(p[0] for p in q)
        max_lat = max(p[0] for p in q)
        min_lon = min(p[1] for p in q)
        max_lon = max(p[1] for p in q)
        encoded.append((min_lat, max_lat, min_lon, max_lon, q))
        total_pts += len(q)
    return encoded, total_pts


def write_binary(out_path: str, detail_rings, overview_rings):
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(b"SDRMAP01")
        f.write(struct.pack("<II", len(detail_rings), len(overview_rings)))
        for rings in (detail_rings, overview_rings):
            for min_lat, max_lat, min_lon, max_lon, pts in rings:
                f.write(struct.pack("<hhhhI", min_lat, max_lat, min_lon, max_lon, len(pts)))
                buf = bytearray(len(pts) * 4)
                for idx, (la, lo) in enumerate(pts):
                    struct.pack_into("<hh", buf, idx * 4, la, lo)
                f.write(buf)


def main():
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <ne_50m_land.geojson> <output.bin>", file=sys.stderr)
        sys.exit(2)

    in_path, out_path = sys.argv[1], sys.argv[2]
    with open(in_path, "r", encoding="utf-8") as f:
        geojson = json.load(f)

    raw_rings = extract_outer_rings(geojson)
    print(f"Loaded {len(raw_rings)} outer land rings from {in_path}")

    detail_rings, detail_pts = encode_rings(raw_rings, tol=0.015, min_span_deg=0.0)
    overview_rings, overview_pts = encode_rings(raw_rings, tol=0.18, min_span_deg=0.35)

    write_binary(out_path, detail_rings, overview_rings)
    size_bytes = os.path.getsize(out_path)
    print(
        f"Detail LOD:   {len(detail_rings)} rings, {detail_pts} pts\n"
        f"Overview LOD: {len(overview_rings)} rings, {overview_pts} pts\n"
        f"Output:       {out_path} ({size_bytes / 1024.0:.1f} KB)"
    )


if __name__ == "__main__":
    main()
