import Foundation
import QalmCore

/// The Power probe group. Every factory here is listed in `ProbeRegistry.all`.
enum PowerProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(PowerSourcesProbe.self) { _ in PowerSourcesProbe() },
    ]
}
