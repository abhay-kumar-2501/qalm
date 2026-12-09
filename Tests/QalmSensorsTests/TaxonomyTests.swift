import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// The data taxonomy (spec 0A) enforced against the live catalogue: one category per leaf, one
/// probe per ID, no N leaf ever produced, every category a dashboard page.
@Suite struct TaxonomyTests {
    let factories = ProbeRegistry.all

    @Test func everyDeclaredMetricIsALeaf() {
        for f in factories {
            for id in f.metricIDs {
                #expect(MetricTaxonomy.leaf(id) != nil, "\(f.id) declares \(id), which is not in 0A")
            }
        }
    }

    @Test func noIDIsDeclaredByTwoProbes() {
        var owner: [MetricID: String] = [:]
        for f in factories {
            for id in f.metricIDs {
                #expect(owner[id] == nil, "\(id) is declared by \(owner[id] ?? "") and \(f.id)")
                owner[id] = f.id
            }
        }
    }

    @Test func probeIDsAreUnique() {
        let ids = factories.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func notAvailableLeavesHaveNoProbe() {
        let declared = Set(factories.flatMap(\.metricIDs))
        for leaf in MetricTaxonomy.leaves where leaf.status == .notAvailable {
            #expect(!declared.contains(leaf.id), "\(leaf.id) is N and must never be produced")
        }
        // The Island's brightness readout: a change watch that runs only while listened to.
        #expect(factories.filter { $0.metricIDs.contains("display.brightnessEvents") }.map(\.id) == ["display.brightnessWatch"])
    }

    @Test func everyCategoryHasAPage() {
        let codes = MetricCategory.allCases.map(\.pageCode)
        #expect(Set(codes).count == 12)
    }

    /// Every verified leaf has a probe, except the few the spec routes elsewhere. Unverified leaves
    /// without a probe are hidden on purpose (decisions in the PR).
    @Test func verifiedLeavesAreCovered() {
        let declared = Set(factories.flatMap(\.metricIDs))
        let missing = MetricTaxonomy.leaves
            .filter { $0.status == .verified && !declared.contains($0.id) }
            .map(\.id.rawValue)
        #expect(missing.isEmpty, "verified leaves without a probe: \(missing)")
    }

    /// Discovers every probe on this Mac (no sampling) and checks each live descriptor: its
    /// category is the leaf's, its ID was declared by its probe, and no ID comes from two probes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func liveCatalogueMatchesTheTaxonomy() {
        var seen: [MetricID: String] = [:]
        for f in factories {
            let declared = Set(f.metricIDs)
            for d in f.make(SensorOptions()).discover() {
                #expect(d.category == MetricTaxonomy.leaf(d.id)?.category, "\(d.id) filed under \(d.category)")
                #expect(declared.contains(d.id), "\(f.id) discovered undeclared \(d.id)")
                #expect(seen[d.id] == nil, "\(d.id) discovered by two probes")
                #expect(d.shortLabel.count <= 4)
                if f.isUndocumented == false { #expect(!d.source.isUndocumented, "\(d.id) in public probe \(f.id)") }
                seen[d.id] = f.id
            }
        }
    }

    /// The views' references (spec 0A "Views that reference them") that the hub itself places.
    @Test func backgroundHistoryMetricsExist() {
        for id in LiveSensorHub.backgroundHistoryMetrics {
            #expect(MetricTaxonomy.leaf(id) != nil)
        }
    }

    /// Visible words are American English (audit MB-17). Reads the source of the files that hold
    /// Mac Stats and Sensors strings and checks every code line (comments are not shown to anyone).
    @Test func visibleWordsAreAmericanEnglish() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = [
            "Sources/QalmTelemetry/Views/PanelCards.swift",
            "Sources/QalmTelemetry/Panels/ChargeAdvisor.swift",
            "Sources/QalmTelemetry/Panels/NetworkTest.swift",
            "Sources/QalmTelemetry/TelemetryWindowController.swift",
            "Sources/QalmSensors/Settings/SensorsPaneModel.swift",
            "Sources/QalmSensors/Settings/SensorsSettingsView.swift",
            "Sources/QalmSensors/Probes/Compute/GPUStatsProbe.swift",
            "Sources/QalmSensors/Probes/Display/DisplayGeometryProbe.swift",
            "Sources/QalmSensors/Probes/Thermal/SMCProbe.swift",
            "Sources/QalmSensors/Probes/Input/TrackpadPressureProbe.swift",
            "Sources/QalmSensors/Probes/Power/PowerSourcesProbe.swift",
            "Sources/QalmCore/Sensors/MetricTaxonomy.swift",
        ]
        let banned = try Regex(#"(?i:\b(colours?|utilis\w*|optimis(?:ed|e|ing|ation)|normalis\w*|unlabell\w*)\b)|\bCancelled\b"#)
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                var code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("//") { continue }
                if let comment = code.range(of: " // ") { code = String(code[..<comment.lowerBound]) }
                #expect(code.firstMatch(of: banned) == nil, "\(file):\(n + 1) has a non-American word")
            }
        }
    }
}
