import Foundation
import QalmCore

/// `network.quality` (spec 4.5, 10.6): download, upload, responsiveness and base RTT from
/// `/usr/bin/networkQuality -c`. The hub never runs the tool: the network test in QalmTelemetry
/// runs it on the user's request (after its metered-path warning) and hands the result back with
/// `SensorHubProviding.record` (`OnDemandRead.recorded`). This probe only lists the leaf while the
/// tool exists, so the drill-down, export, automations and `read_telemetry` see the last result.
final class NetworkQualityProbe: SensorProbe, @unchecked Sendable {
    static let id = "network.quality"
    static let isUndocumented = false
    static let title = "Network quality (networkQuality, on demand)"
    static let metricIDs: [MetricID] = ["network.quality"]
    static let executable = "/usr/bin/networkQuality"

    /// Element order of the vector value.
    static let elements = ["download Mbit/s", "upload Mbit/s", "responsiveness RPM", "base RTT ms"]

    var onDemand: [MetricID: OnDemandRead] { ["network.quality": .recorded] }

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: Self.executable) else { return [] }
        return [.leaf("network.quality", "Network quality", short: "NQ", unit: .none,
                      source: .commandLine("\(Self.executable) -c"), maxDemand: .event,
                      note: "Last network test: \(Self.elements.joined(separator: ", ")). Runs only when you start the test")]
    }

    /// Never scheduled (`isOnDemandOnly`).
    func sample() -> [MetricReading] { [] }
}
