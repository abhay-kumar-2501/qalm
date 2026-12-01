import Foundation
import QalmCore

/// The Storage probe group. Every factory here is listed in `ProbeRegistry.all`.
enum StorageProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(StorageVolumesProbe.self) { _ in StorageVolumesProbe() },
        ProbeFactory(StorageThroughputProbe.self) { _ in StorageThroughputProbe() },
        ProbeFactory(StorageSMARTProbe.self) { _ in StorageSMARTProbe() },
        ProbeFactory(StorageIdentityProbe.self) { _ in StorageIdentityProbe() },
    ]
}
