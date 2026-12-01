import AppKit
import Darwin
import Foundation
import QalmCore

/// Mounted volumes, capacity of the startup volume and its file system (spec 4.5 "Storage", class P).
/// Capacity comes from `URLResourceValues`; mount and unmount notifications refresh the list.
/// `volumeIsEncrypted` is never read: it reports false on the APFS system volume with FileVault on.
final class StorageVolumesProbe: SensorProbe, @unchecked Sendable {
    static let id = "storage.volumes"
    static let isUndocumented = false
    static let title = "Volumes and capacity"
    static let metricIDs: [MetricID] = [
        "storage.volumes", "storage.total", "storage.available", "storage.availableImportant", "storage.fileSystem",
    ]

    /// One mounted volume as shown in the list.
    struct Volume: Equatable {
        var name: String
        var total: Int64
        var isRoot: Bool
    }

    private var observers: [any NSObjectProtocol] = []

    var hasEvents: Bool { true }
    var budget: TimeInterval { 0.1 }

    func discover() -> [MetricDescriptor] {
        let url = MetricSource.publicAPI("URLResourceValues volume capacity keys")
        return [
            .leaf("storage.volumes", "Mounted volumes", short: "VOLS", unit: .none,
                  source: .publicAPI("FileManager.mountedVolumeURLs"), maxDemand: .event, identifying: true,
                  note: "Volume names can contain your name"),
            .leaf("storage.total", "Capacity", short: "SIZE", unit: .bytes, source: url, maxDemand: .slow),
            .leaf("storage.available", "Available", short: "FREE", unit: .bytes, source: url, maxDemand: .slow, history: true,
                  note: "Free space, not counting purgeable files"),
            .leaf("storage.availableImportant", "Available for important use", short: "AVL+", unit: .bytes, source: url,
                  maxDemand: .slow, history: true, note: "Includes purgeable space; the figure Finder shows"),
            .leaf("storage.fileSystem", "File system", short: "FS", unit: .none,
                  source: .publicAPI("statfs f_fstypename"), maxDemand: .event),
        ]
    }

    func sample() -> [MetricReading] {
        var out: [MetricReading] = []
        let now = Date()
        out.append(.text("storage.volumes", Self.volumeListText(Self.mountedVolumes()), at: now))
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) {
            if let total = v.volumeTotalCapacity { out.append(.number("storage.total", Double(total), at: now)) }
            if let avail = v.volumeAvailableCapacity { out.append(.number("storage.available", Double(avail), at: now)) }
            if let important = v.volumeAvailableCapacityForImportantUsage {
                out.append(.number("storage.availableImportant", Double(important), at: now))
            }
        }
        if let fs = Self.fileSystemName(path: "/") { out.append(.text("storage.fileSystem", fs, at: now)) }
        return out
    }

    // MARK: Pure helpers

    /// "Macintosh HD (245 GB) · Backup (1 TB)". The startup volume first, then by name.
    static func volumeListText(_ volumes: [Volume]) -> String {
        let sorted = volumes.sorted { a, b in
            if a.isRoot != b.isRoot { return a.isRoot }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return sorted.map { "\($0.name) (\(capacityText($0.total)))" }.joined(separator: " · ")
    }

    /// Decimal units as macOS shows disk sizes: "245 GB", "1 TB", "512 MB".
    static func capacityText(_ bytes: Int64) -> String {
        let b = Double(bytes)
        if b >= 1e12 { return trimmed(b / 1e12) + " TB" }
        if b >= 1e9 { return trimmed(b / 1e9) + " GB" }
        if b >= 1e6 { return trimmed(b / 1e6) + " MB" }
        return trimmed(b / 1e3) + " KB"
    }

    private static func trimmed(_ value: Double) -> String {
        let s = String(format: value >= 100 ? "%.0f" : "%.1f", value)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }

    static func fileSystemName(path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        return withUnsafePointer(to: &fs.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
    }

    static func mountedVolumes() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return Volume(name: v.volumeName ?? url.lastPathComponent, total: Int64(v.volumeTotalCapacity ?? 0),
                          isRoot: v.volumeIsRootFileSystem ?? false)
        }
    }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                emit(self.sample())
            })
        }
    }

    func stopEvents() {
        let center = NSWorkspace.shared.notificationCenter
        for o in observers { center.removeObserver(o) }
        observers.removeAll()
    }
}
