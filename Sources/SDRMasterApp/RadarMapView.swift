import SDRMasterCore
import SwiftUI

enum RadarRangeOption: String, CaseIterable, Identifiable {
    case auto = "auto"
    case km25 = "25"
    case km60 = "60"
    case km120 = "120"
    case km200 = "200"
    case km400 = "400"
    case km600 = "600"
    case km1000 = "1000"
    case km2000 = "2000"
    case km5000 = "5000"
    case km10000 = "10000"
    case km18000 = "18000"

    var id: String { rawValue }

    static let fixedCases: [RadarRangeOption] = [
        .km25, .km60, .km120, .km200, .km400, .km600, .km1000, .km2000, .km5000, .km10000, .km18000,
    ]

    var fixedKm: Double? {
        switch self {
        case .auto: return nil
        case .km25: return 25
        case .km60: return 60
        case .km120: return 120
        case .km200: return 200
        case .km400: return 400
        case .km600: return 600
        case .km1000: return 1000
        case .km2000: return 2000
        case .km5000: return 5000
        case .km10000: return 10000
        case .km18000: return 18000
        }
    }

    var label: String {
        switch self {
        case .auto: return "自動"
        case .km25: return "25 km"
        case .km60: return "60 km"
        case .km120: return "120 km"
        case .km200: return "200 km"
        case .km400: return "400 km"
        case .km600: return "600 km"
        case .km1000: return "1000 km"
        case .km2000: return "2000 km"
        case .km5000: return "5000 km"
        case .km10000: return "10000 km"
        case .km18000: return "18000 km"
        }
    }

    static func resolveKm(
        option: RadarRangeOption,
        defaultKm: Double,
        centerLat: Double,
        centerLon: Double,
        targets: [RadarTarget]
    ) -> Double {
        if let fixed = option.fixedKm {
            return fixed
        }
        guard !targets.isEmpty else { return defaultKm }
        let maxDist = targets.map {
            MaidenheadGrid.distanceKm(
                fromLat: centerLat,
                fromLon: centerLon,
                toLat: $0.lat,
                toLon: $0.lon
            )
        }.max() ?? 0
        let needed = max(maxDist * 1.18, 25.0)
        let steps: [Double] = [
            25, 40, 60, 100, 120, 200, 300, 400, 600, 800, 1000,
            1500, 2000, 3000, 5000, 8000, 10000, 14000, 18000, 20000,
        ]
        if let snapped = steps.first(where: { $0 >= needed }) {
            return snapped
        }
        return min(20000, ceil(needed / 1000.0) * 1000.0)
    }

    func stepZoomIn(effectiveKm: Double) -> RadarRangeOption {
        if let idx = Self.fixedCases.firstIndex(of: self) {
            return idx > 0 ? Self.fixedCases[idx - 1] : self
        }
        return Self.fixedCases.last(where: { ($0.fixedKm ?? 0) < effectiveKm }) ?? .km25
    }

    func stepZoomOut(effectiveKm: Double) -> RadarRangeOption {
        if let idx = Self.fixedCases.firstIndex(of: self) {
            return idx + 1 < Self.fixedCases.count ? Self.fixedCases[idx + 1] : self
        }
        return Self.fixedCases.first(where: { ($0.fixedKm ?? 0) > effectiveKm }) ?? .km18000
    }
}

struct RadarTarget: Identifiable {
    let id: String
    let lat: Double
    let lon: Double
    let label: String
    let hiddenLabel: String
    let color: Color
    let isRelayed: Bool
    let headingDeg: Double?

    init(
        id: String,
        lat: Double,
        lon: Double,
        label: String,
        hiddenLabel: String = "",
        color: Color,
        isRelayed: Bool = false,
        headingDeg: Double? = nil
    ) {
        self.id = id
        self.lat = lat
        self.lon = lon
        self.label = label
        self.hiddenLabel = hiddenLabel
        self.color = color
        self.isRelayed = isRelayed
        self.headingDeg = headingDeg
    }
}

struct RadarLegendItem: Identifiable {
    let id: String
    let label: String
    let color: Color
    let isDiamond: Bool
}

enum RadarVectorMap {
    struct GeoPoint {
        let lat: Double
        let lon: Double
    }

    /// Exact Azimuthal Equidistant (正距方位図法) projection centered on QTH.
    static func project(
        lat: Double,
        lon: Double,
        centerLat: Double,
        centerLon: Double,
        cx: CGFloat,
        cy: CGFloat,
        radius: CGFloat,
        rangeKm: Double
    ) -> (point: CGPoint, distKm: Double) {
        let deg2rad = Double.pi / 180.0
        let phi1 = centerLat * deg2rad
        let phi2 = lat * deg2rad
        let dLam = (lon - centerLon) * deg2rad

        let sinPhi1 = sin(phi1)
        let cosPhi1 = cos(phi1)
        let sinPhi2 = sin(phi2)
        let cosPhi2 = cos(phi2)
        let cosDLam = cos(dLam)
        let sinDLam = sin(dLam)

        let rawCosC = sinPhi1 * sinPhi2 + cosPhi1 * cosPhi2 * cosDLam
        let cosC = max(-1.0, min(1.0, rawCosC))
        let c = acos(cosC)
        let distKm = 6371.0 * c
        if distKm < 1e-6 {
            return (CGPoint(x: cx, y: cy), 0.0)
        }

        let y = sinDLam * cosPhi2
        let x = cosPhi1 * sinPhi2 - sinPhi1 * cosPhi2 * cosDLam
        let theta = atan2(y, x)
        let scale = distKm / max(rangeKm, 1.0)
        let px = cx + CGFloat(scale * sin(theta)) * radius
        let py = cy - CGFloat(scale * cos(theta)) * radius
        return (CGPoint(x: px, y: py), distKm)
    }

    struct MapRing {
        let minLat: Double
        let maxLat: Double
        let minLon: Double
        let maxLon: Double
        let points: [(Double, Double)]
    }

    /// Compact worldwide Natural Earth 1:50m land dataset (Public Domain), loaded once from ne_50m_land.bin.
    static let mapData: (detail: [MapRing], overview: [MapRing]) = loadMapData()

    static func rings(forRangeKm rangeKm: Double) -> [MapRing] {
        rangeKm >= 2500.0 ? mapData.overview : mapData.detail
    }

    static func ringOverlapsViewport(
        _ ring: MapRing,
        centerLat: Double,
        centerLon: Double,
        rangeKm: Double
    ) -> Bool {
        let marginKm = min(20_000.0, rangeKm * 1.65 + 150.0)
        let dLat = marginKm / 111.0
        if ring.maxLat < centerLat - dLat || ring.minLat > centerLat + dLat {
            return false
        }
        if abs(centerLat) + dLat >= 85.0 || dLat >= 85.0 {
            return true
        }
        let maxAbsLat = min(85.0, abs(centerLat) + dLat)
        let dLon = marginKm / (111.0 * max(0.08, cos(maxAbsLat * Double.pi / 180.0)))
        if dLon >= 180.0 {
            return true
        }
        let minViewLon = centerLon - dLon
        let maxViewLon = centerLon + dLon
        for shift in [-360.0, 0.0, 360.0] {
            if ring.maxLon + shift >= minViewLon && ring.minLon + shift <= maxViewLon {
                return true
            }
        }
        return false
    }

    private static func loadMapData() -> (detail: [MapRing], overview: [MapRing]) {
        var candidates: [URL] = []
        if let url = Bundle.main.url(forResource: "ne_50m_land", withExtension: "bin") {
            candidates.append(url)
        }
        candidates.append(
            Bundle.main.bundleURL.appendingPathComponent("SDRMaster_SDRMasterApp.bundle/ne_50m_land.bin")
        )
        candidates.append(
            URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
                .appendingPathComponent("SDRMaster_SDRMasterApp.bundle/ne_50m_land.bin")
        )
        candidates.append(
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/ne_50m_land.bin")
        )

        for url in candidates {
            guard let data = try? Data(contentsOf: url), let parsed = parseBinary(data) else {
                continue
            }
            return parsed
        }
        return ([], [])
    }

    private static func parseBinary(_ data: Data) -> (detail: [MapRing], overview: [MapRing])? {
        guard data.count >= 16 else { return nil }
        return data.withUnsafeBytes { raw -> (detail: [MapRing], overview: [MapRing])? in
            guard let base = raw.baseAddress else { return nil }
            let magic = Data(bytes: base, count: 8)
            guard magic == Data("SDRMAP01".utf8) else { return nil }

            func readU32(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            func readI16(_ offset: Int) -> Int16 {
                Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))
            }

            let detailCount = Int(readU32(8))
            let overviewCount = Int(readU32(12))
            var offset = 16

            func readRings(count: Int) -> [MapRing]? {
                var rings: [MapRing] = []
                rings.reserveCapacity(count)
                for _ in 0..<count {
                    guard offset + 12 <= data.count else { return nil }
                    let minLat = Double(readI16(offset)) / 100.0
                    let maxLat = Double(readI16(offset + 2)) / 100.0
                    let minLon = Double(readI16(offset + 4)) / 100.0
                    let maxLon = Double(readI16(offset + 6)) / 100.0
                    let ptCount = Int(readU32(offset + 8))
                    offset += 12
                    guard ptCount >= 0, offset + ptCount * 4 <= data.count else { return nil }
                    var pts: [(Double, Double)] = []
                    pts.reserveCapacity(ptCount)
                    for _ in 0..<ptCount {
                        let lat = Double(readI16(offset)) / 100.0
                        let lon = Double(readI16(offset + 2)) / 100.0
                        offset += 4
                        pts.append((lat, lon))
                    }
                    if pts.count >= 3 {
                        rings.append(MapRing(
                            minLat: minLat,
                            maxLat: maxLat,
                            minLon: minLon,
                            maxLon: maxLon,
                            points: pts
                        ))
                    }
                }
                return rings
            }

            guard let detail = readRings(count: detailCount),
                  let overview = readRings(count: overviewCount) else {
                return nil
            }
            return (detail, overview)
        }
    }
}

struct QthRadarControlBar: View {
    @ObservedObject var engine: ReceiverEngine
    @ObservedObject var dataEngine: DataDecoderEngine
    @Binding var qthGridText: String
    @Binding var range: RadarRangeOption
    let effectiveRangeKm: Double

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: engine.settings.hasStationLocation ? "location.fill" : "location")
                .font(.caption)
                .foregroundStyle(engine.settings.hasStationLocation ? .green : .secondary)
            Text(dataEngine.hideRadarLabels
                 ? "QTH: 非表示"
                 : (engine.settings.hasStationLocation
                    ? "QTH: \(engine.settings.stationGridLocator)" + (engine.settings.stationLocationManual ? " (手動)" : " (GPS)")
                    : "QTH: 未設定（平均座標）"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            TextField("PM95vq", text: $qthGridText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 82)
                .controlSize(.small)
                .multilineTextAlignment(.center)
                .onSubmit {
                    if engine.applyStationGridLocator(qthGridText) {
                        qthGridText = engine.settings.stationGridLocator
                    }
                }
            Button("設定") {
                if engine.applyStationGridLocator(qthGridText) {
                    qthGridText = engine.settings.stationGridLocator
                }
            }
            .controlSize(.small)
            Button {
                engine.requestStationLocation(userInitiated: true)
            } label: {
                HStack(spacing: 3) {
                    if engine.isLocatingStation {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "location.circle")
                    }
                    Text("現在地")
                }
            }
            .controlSize(.small)
            .disabled(engine.isLocatingStation)
            if !engine.locationStatus.isEmpty {
                Text(engine.locationStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer()
            Toggle("地図", isOn: $dataEngine.showRadarMap)
                .toggleStyle(.checkbox)
                .font(.caption)
                .controlSize(.small)
                .help("オフライン全世界地図（Natural Earth）の表示切替")
            if dataEngine.hideRadarLabels {
                Button {
                    dataEngine.hideRadarLabels = false
                } label: {
                    Label("HIDE", systemImage: "eye.slash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .help("マップ上のコールサイン・自局グリッド表示を隠す（スクショ用）")
            } else {
                Button {
                    dataEngine.hideRadarLabels = true
                } label: {
                    Label("HIDE", systemImage: "eye.slash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("マップ上のコールサイン・自局グリッド表示を隠す（スクショ用）")
            }
            HStack(spacing: 4) {
                Text("レンジ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    range = range.stepZoomOut(effectiveKm: effectiveRangeKm)
                } label: {
                    Image(systemName: "minus")
                }
                .controlSize(.small)
                .disabled(range == .km18000)
                .help("縮小（広域を表示）")

                Picker("", selection: $range) {
                    ForEach(RadarRangeOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 96)

                Button {
                    range = range.stepZoomIn(effectiveKm: effectiveRangeKm)
                } label: {
                    Image(systemName: "plus")
                }
                .controlSize(.small)
                .disabled(range == .km25)
                .help("拡大（近くを詳細表示）")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct RadarCanvas: View {
    let defaultLat: Double
    let defaultLon: Double
    let centerFixed: Bool
    let centerLabel: String
    let rangeKm: Double
    var isAutoRange: Bool = false
    var showMap: Bool = true
    var hideLabels: Bool = false
    var drawPathsFromCenter: Bool = false
    var legendItems: [RadarLegendItem] = []
    let targets: [RadarTarget]

    private func formatRingKm(_ km: Double) -> String {
        if km >= 1000 {
            let rounded = Int(km.rounded())
            return "\(rounded)km"
        }
        if abs(km - km.rounded()) < 0.05 {
            return "\(Int(km.rounded()))km"
        }
        return String(format: "%.1fkm", km)
    }

    private func pickScaleBarKm(rangeKm: Double, radius: CGFloat) -> (km: Double, width: CGFloat) {
        let candidates: [Double] = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 5000]
        var bestKm = candidates[0]
        var bestW = CGFloat(bestKm / max(rangeKm, 1)) * radius
        var bestErr = abs(bestW - 72.0)
        for c in candidates {
            let w = CGFloat(c / max(rangeKm, 1)) * radius
            if w >= 44 && w <= 115 {
                return (c, w)
            }
            let err = abs(w - 72.0)
            if err < bestErr {
                bestErr = err
                bestKm = c
                bestW = w
            }
        }
        return (bestKm, max(28, min(130, bestW)))
    }

    static func headingTrianglePath(
        at center: CGPoint,
        headingDeg: Double,
        tipLength: CGFloat,
        tailLength: CGFloat,
        halfWidth: CGFloat
    ) -> Path {
        let rad = headingDeg * .pi / 180.0
        let fx = CGFloat(sin(rad))
        let fy = CGFloat(-cos(rad))
        let rx = CGFloat(cos(rad))
        let ry = CGFloat(sin(rad))
        let tip = CGPoint(x: center.x + fx * tipLength, y: center.y + fy * tipLength)
        let rearRight = CGPoint(
            x: center.x - fx * tailLength + rx * halfWidth,
            y: center.y - fy * tailLength + ry * halfWidth
        )
        let rearLeft = CGPoint(
            x: center.x - fx * tailLength - rx * halfWidth,
            y: center.y - fy * tailLength - ry * halfWidth
        )
        var path = Path()
        path.move(to: tip)
        path.addLine(to: rearRight)
        path.addLine(to: rearLeft)
        path.closeSubpath()
        return path
    }

    var body: some View {
        Canvas { ctx, size in
            let fullRect = CGRect(origin: .zero, size: size)
            ctx.fill(Path(fullRect), with: .color(Color(red: 0.04, green: 0.09, blue: 0.14)))
            let cx = size.width / 2
            let cy = size.height / 2
            let radius = max(20, min(cx, cy) - 20)

            let centerLat = (centerFixed || targets.isEmpty) ? defaultLat : targets.map(\.lat).reduce(0, +) / Double(targets.count)
            let centerLon = (centerFixed || targets.isEmpty) ? defaultLon : targets.map(\.lon).reduce(0, +) / Double(targets.count)

            // 1. Offline worldwide Natural Earth coastlines (Azimuthal Equidistant projection)
            if showMap {
                var mapCtx = ctx
                mapCtx.clip(to: Path(fullRect))
                var landPath = Path()
                let rings = RadarVectorMap.rings(forRangeKm: rangeKm)
                for ring in rings {
                    guard RadarVectorMap.ringOverlapsViewport(
                        ring,
                        centerLat: centerLat,
                        centerLon: centerLon,
                        rangeKm: rangeKm
                    ) else {
                        continue
                    }
                    var prevPt: CGPoint? = nil
                    var prevDistKm: Double = 0.0
                    var ringClosed = true
                    var subPath = Path()
                    for (lat, lon) in ring.points {
                        let proj = RadarVectorMap.project(
                            lat: lat, lon: lon,
                            centerLat: centerLat, centerLon: centerLon,
                            cx: cx, cy: cy, radius: radius, rangeKm: rangeKm
                        )
                        if let p0 = prevPt {
                            // Break only across the antipode seam; keep normal edges intact at close zoom.
                            let nearAntipode = (prevDistKm > 18_800.0 || proj.distKm > 18_800.0)
                                && hypot(proj.point.x - p0.x, proj.point.y - p0.y) > radius * 0.9
                            if nearAntipode {
                                ringClosed = false
                                subPath.move(to: proj.point)
                            } else {
                                subPath.addLine(to: proj.point)
                            }
                        } else {
                            subPath.move(to: proj.point)
                        }
                        prevPt = proj.point
                        prevDistKm = proj.distKm
                    }
                    if ringClosed {
                        subPath.closeSubpath()
                    }
                    landPath.addPath(subPath)
                }
                mapCtx.fill(landPath, with: .color(Color(red: 0.10, green: 0.25, blue: 0.24).opacity(0.42)))
                mapCtx.stroke(landPath, with: .color(Color(red: 0.28, green: 0.68, blue: 0.62).opacity(0.55)), lineWidth: 0.9)
            }

            // 2. Diagonal 45° bearings & cardinal crosshairs
            var diag = Path()
            let d = radius * 0.70710678
            diag.move(to: CGPoint(x: cx - d, y: cy - d))
            diag.addLine(to: CGPoint(x: cx + d, y: cy + d))
            diag.move(to: CGPoint(x: cx - d, y: cy + d))
            diag.addLine(to: CGPoint(x: cx + d, y: cy - d))
            ctx.stroke(diag, with: .color(Color.cyan.opacity(0.08)), lineWidth: 1)

            var cross = Path()
            cross.move(to: CGPoint(x: cx - radius, y: cy))
            cross.addLine(to: CGPoint(x: cx + radius, y: cy))
            cross.move(to: CGPoint(x: cx, y: cy - radius))
            cross.addLine(to: CGPoint(x: cx, y: cy + radius))
            ctx.stroke(cross, with: .color(Color.cyan.opacity(0.18)), lineWidth: 1)

            // 3. Four evenly spaced concentric distance rings (25%, 50%, 75%, 100%)
            for frac in [0.25, 0.50, 0.75, 1.00] {
                let r = radius * frac
                let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                let strokeAlpha = (frac >= 0.99) ? 0.35 : 0.18
                ctx.stroke(Path(ellipseIn: rect), with: .color(Color.cyan.opacity(strokeAlpha)), lineWidth: 1)

                if frac >= 0.50 || radius >= 70 {
                    let label = formatRingKm(rangeKm * frac)
                    ctx.draw(
                        Text(label)
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.cyan.opacity(frac >= 0.99 ? 0.82 : 0.62)),
                        at: CGPoint(x: cx + r - 3, y: cy - 7),
                        anchor: .trailing
                    )
                }
            }

            // 4. Compass labels (N / E / S / W)
            let compFont = Font.system(size: 9, weight: .bold, design: .monospaced)
            let compColor = Color.cyan.opacity(0.75)
            ctx.draw(Text("N").font(compFont).foregroundStyle(compColor), at: CGPoint(x: cx, y: cy - radius - 9), anchor: .center)
            ctx.draw(Text("S").font(compFont).foregroundStyle(compColor), at: CGPoint(x: cx, y: cy + radius + 9), anchor: .center)
            ctx.draw(Text("W").font(compFont).foregroundStyle(compColor), at: CGPoint(x: cx - radius - 10, y: cy), anchor: .center)
            ctx.draw(Text("E").font(compFont).foregroundStyle(compColor), at: CGPoint(x: cx + radius + 10, y: cy), anchor: .center)

            // 5. Top-left range badge
            let badgeText = isAutoRange ? "自動 · 半径 \(Int(rangeKm.rounded())) km" : "半径 \(Int(rangeKm.rounded())) km"
            ctx.draw(
                Text(badgeText)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.cyan.opacity(0.88)),
                at: CGPoint(x: 10, y: 13),
                anchor: .leading
            )

            // 6. QTH center marker
            if centerFixed {
                let qthDot = CGRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7)
                ctx.stroke(Path(ellipseIn: qthDot), with: .color(Color.white.opacity(0.9)), lineWidth: 1.5)
                if !hideLabels && !centerLabel.isEmpty {
                    ctx.draw(
                        Text(centerLabel)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.85)),
                        at: CGPoint(x: cx + 6, y: cy + 9),
                        anchor: .leading
                    )
                }
            }

            // 7. Targets + optional great-circle propagation paths
            var outOfRangeCount = 0
            var projectedTargets: [(RadarTarget, CGPoint)] = []
            for t in targets {
                let proj = RadarVectorMap.project(
                    lat: t.lat, lon: t.lon,
                    centerLat: centerLat, centerLon: centerLon,
                    cx: cx, cy: cy, radius: radius, rangeKm: rangeKm
                )
                let pt = proj.point
                guard pt.x >= 6 && pt.x <= size.width - 6 && pt.y >= 6 && pt.y <= size.height - 6 else {
                    outOfRangeCount += 1
                    continue
                }
                projectedTargets.append((t, pt))
            }

            if drawPathsFromCenter {
                for (t, pt) in projectedTargets {
                    var line = Path()
                    line.move(to: CGPoint(x: cx, y: cy))
                    line.addLine(to: pt)
                    ctx.stroke(line, with: .color(t.color.opacity(0.38)), lineWidth: 1.0)
                }
            }

            for (t, pt) in projectedTargets {
                let drawnLabel = hideLabels ? t.hiddenLabel : t.label
                if t.isRelayed {
                    var diamond = Path()
                    diamond.move(to: CGPoint(x: pt.x, y: pt.y - 5))
                    diamond.addLine(to: CGPoint(x: pt.x + 5, y: pt.y))
                    diamond.addLine(to: CGPoint(x: pt.x, y: pt.y + 5))
                    diamond.addLine(to: CGPoint(x: pt.x - 5, y: pt.y))
                    diamond.closeSubpath()
                    ctx.fill(diamond, with: .color(t.color))
                    ctx.stroke(diamond, with: .color(.white.opacity(0.85)), lineWidth: 1)
                    if !drawnLabel.isEmpty {
                        ctx.draw(Text(drawnLabel).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color(red: 0.92, green: 0.84, blue: 1.0)),
                                 at: CGPoint(x: pt.x + 8, y: pt.y - 8), anchor: .leading)
                    }
                } else if let heading = t.headingDeg, heading.isFinite {
                    let glowTri = Self.headingTrianglePath(
                        at: pt,
                        headingDeg: heading,
                        tipLength: 9.5,
                        tailLength: 6.5,
                        halfWidth: 6.2
                    )
                    ctx.fill(glowTri, with: .color(t.color.opacity(0.28)))
                    let tri = Self.headingTrianglePath(
                        at: pt,
                        headingDeg: heading,
                        tipLength: 7.0,
                        tailLength: 5.0,
                        halfWidth: 4.5
                    )
                    ctx.fill(tri, with: .color(t.color))
                    ctx.stroke(tri, with: .color(Color.black.opacity(0.55)), lineWidth: 0.8)
                    if !drawnLabel.isEmpty {
                        ctx.draw(Text(drawnLabel).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white),
                                 at: CGPoint(x: pt.x + 9, y: pt.y - 8), anchor: .leading)
                    }
                } else {
                    let glow = CGRect(x: pt.x - 6.5, y: pt.y - 6.5, width: 13, height: 13)
                    ctx.fill(Path(ellipseIn: glow), with: .color(t.color.opacity(0.28)))
                    let dot = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                    ctx.fill(Path(ellipseIn: dot), with: .color(t.color))
                    if !drawnLabel.isEmpty {
                        ctx.draw(Text(drawnLabel).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white),
                                 at: CGPoint(x: pt.x + 8, y: pt.y - 8), anchor: .leading)
                    }
                }
            }

            // 8. Top-right out-of-range warning
            if outOfRangeCount > 0 {
                ctx.draw(
                    Text("範囲外 \(outOfRangeCount)件")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.orange.opacity(0.92)),
                    at: CGPoint(x: size.width - 10, y: 13),
                    anchor: .trailing
                )
            }

            // 9. Bottom-left legend
            if !legendItems.isEmpty {
                var lx: CGFloat = 10
                let ly = size.height - 13
                for item in legendItems {
                    if item.isDiamond {
                        var diamond = Path()
                        diamond.move(to: CGPoint(x: lx + 4, y: ly - 4))
                        diamond.addLine(to: CGPoint(x: lx + 8, y: ly))
                        diamond.addLine(to: CGPoint(x: lx + 4, y: ly + 4))
                        diamond.addLine(to: CGPoint(x: lx, y: ly))
                        diamond.closeSubpath()
                        ctx.fill(diamond, with: .color(item.color))
                        ctx.stroke(diamond, with: .color(.white.opacity(0.85)), lineWidth: 0.8)
                    } else {
                        ctx.fill(Path(ellipseIn: CGRect(x: lx + 0.5, y: ly - 3.5, width: 7, height: 7)), with: .color(item.color))
                    }
                    ctx.draw(
                        Text(item.label).font(.system(size: 9, weight: .medium)).foregroundStyle(Color.white.opacity(0.80)),
                        at: CGPoint(x: lx + 12, y: ly),
                        anchor: .leading
                    )
                    lx += 16 + CGFloat(item.label.count) * 9.5 + 10
                }
            }

            // 10. Bottom-right dynamic scale bar
            let bar = pickScaleBarKm(rangeKm: rangeKm, radius: radius)
            let bx1 = size.width - 12
            let bx0 = bx1 - bar.width
            let by = size.height - 10
            var ruler = Path()
            ruler.move(to: CGPoint(x: bx0, y: by - 4))
            ruler.addLine(to: CGPoint(x: bx0, y: by))
            ruler.addLine(to: CGPoint(x: bx1, y: by))
            ruler.addLine(to: CGPoint(x: bx1, y: by - 4))
            let bmid = 0.5 * (bx0 + bx1)
            ruler.move(to: CGPoint(x: bmid, y: by - 2.5))
            ruler.addLine(to: CGPoint(x: bmid, y: by))
            ctx.stroke(ruler, with: .color(Color.white.opacity(0.85)), lineWidth: 1.2)
            ctx.draw(
                Text("\(Int(bar.km)) km")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.85)),
                at: CGPoint(x: bmid, y: by - 10),
                anchor: .center
            )
        }
    }
}
