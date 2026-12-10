import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Runs every real probe once on this Mac: discover, sample, check each value against its
/// descriptor. Skipped on CI (headless runner, other hardware). Set `QALM_PROBE_DUMP=1` to print
/// every reading, which is how the leaves were checked against SENSORS.md.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "runs every real probe on this Mac, outside CI"))
struct LiveProbeSmokeTests {
    static let dump = ProcessInfo.processInfo.environment["QALM_PROBE_DUMP"] != nil

    @Test(arguments: ProbeRegistry.all.map(\.id))
    func probeSamplesPlausibleValues(_ probeID: String) throws {
        let factory = try #require(ProbeRegistry.all.first { $0.id == probeID })
        let probe = factory.make(SensorOptions())
        let descriptors = probe.discover()
        let declared = Set(factory.metricIDs)
        for d in descriptors {
            #expect(declared.contains(d.id), "\(probeID) discovered undeclared \(d.id)")
            #expect(MetricTaxonomy.leaf(d.id) != nil, "\(d.id) is not a leaf of 0A")
        }
        guard !descriptors.isEmpty else {
            if Self.dump { print("[\(probeID)] hidden on this Mac") }
            return
        }
        let started = Date()
        let readings = probe.sample()
        let elapsed = Date().timeIntervalSince(started)
        let byID = Dictionary(descriptors.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for r in readings {
            let d = try #require(byID[r.id], "\(probeID) produced undeclared \(r.id)")
            if d.source.isUndocumented || factory.isUndocumented {
                #expect(RangeCheck.accepts(r.value, unit: d.unit), "\(r.id) out of range: \(r.value)")
            }
            if Self.dump { print("[\(probeID)] \(r.id) = \(HUDFormat.reading(r.value, descriptor: d)) (\(r.quality))") }
        }
        if Self.dump { print("[\(probeID)] \(readings.count) readings in \(Int(elapsed * 1000)) ms (budget \(Int(probe.budget * 1000)) ms)") }
    }
}
