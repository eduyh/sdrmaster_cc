import CoreLocation
import Foundation

public enum MaidenheadGrid {
    /// Parses a 4-, 6-, or 8-character Maidenhead grid locator (case-insensitive)
    /// into its cell-center coordinate and canonical display string (e.g. "PM95vq").
    public static func toCoordinate(_ raw: String) -> (lat: Double, lon: Double, normalized: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 4 || trimmed.count == 6 || trimmed.count == 8 else { return nil }
        let chars = Array(trimmed.uppercased().utf8)

        // Field: A-R (18 x 20 deg lon, 18 x 10 deg lat)
        guard (65...82).contains(chars[0]), (65...82).contains(chars[1]) else { return nil }
        var lon = Double(chars[0] - 65) * 20.0 - 180.0
        var lat = Double(chars[1] - 65) * 10.0 - 90.0

        // Square: 0-9 (2 deg lon, 1 deg lat)
        guard (48...57).contains(chars[2]), (48...57).contains(chars[3]) else { return nil }
        lon += Double(chars[2] - 48) * 2.0
        lat += Double(chars[3] - 48) * 1.0

        var lonStep = 2.0
        var latStep = 1.0
        var normalized = String(bytes: [chars[0], chars[1], chars[2], chars[3]], encoding: .ascii)!

        if chars.count >= 6 {
            // Subsquare: a-x (5' lon = 2/24 deg, 2.5' lat = 1/24 deg)
            guard (65...88).contains(chars[4]), (65...88).contains(chars[5]) else { return nil }
            lonStep = 2.0 / 24.0
            latStep = 1.0 / 24.0
            lon += Double(chars[4] - 65) * lonStep
            lat += Double(chars[5] - 65) * latStep
            normalized.append(Character(UnicodeScalar(chars[4] + 32)))
            normalized.append(Character(UnicodeScalar(chars[5] + 32)))
        }

        if chars.count == 8 {
            // Extended square: 0-9
            guard (48...57).contains(chars[6]), (48...57).contains(chars[7]) else { return nil }
            lonStep /= 10.0
            latStep /= 10.0
            lon += Double(chars[6] - 48) * lonStep
            lat += Double(chars[7] - 48) * latStep
            normalized.append(Character(UnicodeScalar(chars[6])))
            normalized.append(Character(UnicodeScalar(chars[7])))
        }

        lon += lonStep * 0.5
        lat += latStep * 0.5
        return (lat: lat, lon: lon, normalized: normalized)
    }

    /// Encodes a WGS84 latitude/longitude into a 4-, 6-, or 8-character Maidenhead grid locator.
    public static func fromCoordinate(lat: Double, lon: Double, precision: Int = 6) -> String {
        let clampedLon = max(-180.0, min(179.999999, lon)) + 180.0
        let clampedLat = max(-90.0, min(89.999999, lat)) + 90.0

        let fieldLon = Int(clampedLon / 20.0)
        let fieldLat = Int(clampedLat / 10.0)
        var remLon = clampedLon - Double(fieldLon) * 20.0
        var remLat = clampedLat - Double(fieldLat) * 10.0

        let sqLon = Int(remLon / 2.0)
        let sqLat = Int(remLat / 1.0)
        remLon -= Double(sqLon) * 2.0
        remLat -= Double(sqLat) * 1.0

        var out = ""
        out.append(Character(UnicodeScalar(65 + fieldLon)!))
        out.append(Character(UnicodeScalar(65 + fieldLat)!))
        out.append(Character(UnicodeScalar(48 + sqLon)!))
        out.append(Character(UnicodeScalar(48 + sqLat)!))

        if precision >= 6 {
            let subLon = min(23, Int(remLon / (2.0 / 24.0)))
            let subLat = min(23, Int(remLat / (1.0 / 24.0)))
            remLon -= Double(subLon) * (2.0 / 24.0)
            remLat -= Double(subLat) * (1.0 / 24.0)
            out.append(Character(UnicodeScalar(97 + subLon)!))
            out.append(Character(UnicodeScalar(97 + subLat)!))

            if precision >= 8 {
                let extLon = min(9, Int(remLon / (2.0 / 240.0)))
                let extLat = min(9, Int(remLat / (1.0 / 240.0)))
                out.append(Character(UnicodeScalar(48 + extLon)!))
                out.append(Character(UnicodeScalar(48 + extLat)!))
            }
        }
        return out
    }

    /// Great-circle distance in kilometers using the Haversine formula.
    public static func distanceKm(fromLat: Double, fromLon: Double, toLat: Double, toLon: Double) -> Double {
        let r = 6371.0
        let dLat = (toLat - fromLat) * .pi / 180.0
        let dLon = (toLon - fromLon) * .pi / 180.0
        let lat1 = fromLat * .pi / 180.0
        let lat2 = toLat * .pi / 180.0
        let a = sin(dLat * 0.5) * sin(dLat * 0.5)
            + cos(lat1) * cos(lat2) * sin(dLon * 0.5) * sin(dLon * 0.5)
        let c = 2.0 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
        return r * c
    }
}

@MainActor
public final class StationLocationManager: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var pendingRequest = false
    private var userInitiatedRequest = false

    public var onUpdate: ((Double, Double) -> Void)?
    public var onError: ((String) -> Void)?

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    public func requestOnce(userInitiated: Bool) {
        userInitiatedRequest = userInitiated
        let status = manager.authorizationStatus
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            pendingRequest = true
            manager.requestLocation()
        case .notDetermined:
            pendingRequest = true
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            pendingRequest = false
            onError?("位置情報が許可されていません（システム設定 → プライバシーとセキュリティ → 位置情報サービス）")
        @unknown default:
            pendingRequest = false
            onError?("位置情報サービスを利用できません")
        }
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = manager.authorizationStatus
            guard self.pendingRequest else { return }
            switch status {
            case .authorizedAlways, .authorizedWhenInUse:
                manager.requestLocation()
            case .denied, .restricted:
                self.pendingRequest = false
                self.onError?("位置情報が拒否されました（グリッドロケータで手動設定できます）")
            default:
                break
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let lat = loc.coordinate.latitude
        let lon = loc.coordinate.longitude
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingRequest = false
            self.onUpdate?(lat, lon)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let msg = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingRequest = false
            if self.userInitiatedRequest {
                self.onError?("現在地取得に失敗しました: \(msg)")
            } else {
                self.onError?("起動時の現在地取得をスキップしました（手動設定可）")
            }
        }
    }
}
