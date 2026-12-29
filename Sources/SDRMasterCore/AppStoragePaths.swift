import Foundation

/// Centralized storage paths for SDR-Master with seamless migration from legacy SDR1Seg.
public enum AppStoragePaths {
    private static let migrateOnce: Void = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let newDir = base.appendingPathComponent("SDR-Master", isDirectory: true)
        let oldDir = base.appendingPathComponent("SDR1Seg", isDirectory: true)
        if !fm.fileExists(atPath: newDir.path) && fm.fileExists(atPath: oldDir.path) {
            try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)
            if let items = try? fm.contentsOfDirectory(atPath: oldDir.path) {
                for item in items where item.hasSuffix(".json") {
                    let src = oldDir.appendingPathComponent(item)
                    let dst = newDir.appendingPathComponent(item)
                    try? fm.copyItem(at: src, to: dst)
                }
            }
        }
    }()

    public static var appSupportDirectory: URL {
        _ = migrateOnce
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SDR-Master", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var defaultRecordingsDirectory: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies", isDirectory: true)
            .appendingPathComponent("SDR-Master", isDirectory: true)
        return dir
    }

    public static func appSupportFile(_ filename: String) -> URL {
        appSupportDirectory.appendingPathComponent(filename)
    }
}
