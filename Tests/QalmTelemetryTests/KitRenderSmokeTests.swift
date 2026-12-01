import AppKit
import QalmCore
import SwiftUI
import Testing
@testable import QalmTelemetry

/// Hosts each kit view and the four showcase pages offscreen with fixture data, in light and
/// dark, with full data and with the undocumented metrics missing. A crash or a blank drawing
/// fails. Needs a window server, so it is skipped on CI runners.
@MainActor @Suite struct KitRenderSmokeTests {
    /// What the Mac shows with "Undocumented sensors" off: no SoC rails, no adapter telemetry,
    /// no core map, no die sensors, no cluster temperatures.
    static let undocumented: Set<MetricID> = Set(TelemetryLayout.powerRails) .union([
        "power.systemIn", "power.systemLoad", "power.adapterLoss", "cpu.coreMap", "cpu.dvfsTables", "thermal.soc.sensors",
        "thermal.pCluster", "thermal.eCluster", "thermal.gpu", "battery.cellVoltages", "battery.cellImbalance",
        "cpu.frequency.p", "cpu.frequency.e", "gpu.frequency", "thermal.vrm", "thermal.wifi", "thermal.ambient",
    ])

    func rig(excluding: Set<MetricID> = []) -> (Harness, TelemetryModel) {
        let h = Harness(catalog: KitFixtures.catalog(excluding: excluding))
        KitFixtures.populate(h.hub)
        return (h, KitFixtures.model(h))
    }

    func expectDrawn<V: View>(_ view: V, _ size: CGSize, _ name: String) {
        for dark in [false, true] {
            guard let rep = KitFixtures.draw(view, size: size, dark: dark) else {
                Issue.record("\(name) did not render")
                continue
            }
            #expect(KitFixtures.distinctColours(rep) > 3, "\(name) drew nothing (dark: \(dark))")
        }
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func kitViewsDrawWithAndWithoutData() async throws {
        for excluding in [Set<MetricID>(), Self.undocumented] {
            let (h, model) = rig(excluding: excluding)
            model.select(page: .category(.compute))
            KitFixtures.fillTrails(h.hub)
            model.select(page: .category(.thermal))
            KitFixtures.fillTrails(h.hub)
            let reader = HeroReader(model: model)
            let label = excluding.isEmpty ? "full" : "undocumented off"
            expectDrawn(PowerFlowCard(model: model), CGSize(width: 600, height: 300), "power flow (\(label))")
            expectDrawn(ComplicationRow(model: model), CGSize(width: 600, height: 160), "complications (\(label))")
            expectDrawn(BatteryPackView(reader: reader), CGSize(width: 700, height: 220), "battery pack (\(label))")
            expectDrawn(ThermalHero(model: model), CGSize(width: 600, height: 560), "thermal (\(label))")
            expectDrawn(ComputeHero(model: model), CGSize(width: 600, height: 700), "compute (\(label))")
            if let trail = model.sampler.trail(for: "cpu.load.perCore") {
                #expect(trail.filledColumns >= 299)
                expectDrawn(CoreHeatmap(trail: trail, rows: .make(map: CoreMapText.parse("E 0–5 · P 6–9"), count: trail.rows)),
                            CGSize(width: 500, height: 160), "heatmap (\(label))")
            } else {
                Issue.record("no per-core trail")
            }
            await Task.yield()
            model.shutDown()
            #expect(h.hub.activeSubscriptions.isEmpty)
        }
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func smallKitPartsDraw() {
        let d = Catalog.descriptor("thermal.soc.max", .celsius, range: 20...110, warnAbove: 95, criticalAbove: 105)
        let samples = (0..<300).map { MetricSample(date: Date().addingTimeInterval(Double($0 - 300) * 2), value: 40 + sin(Double($0) / 9) * 8) }
        expectDrawn(Sparkline(samples: samples, second: samples.map { MetricSample(date: $0.date, value: $0.value - 6) },
                              threshold: 50, cursor: Date().addingTimeInterval(-100)), CGSize(width: 200, height: 50), "sparkline")
        expectDrawn(ScaleBar(value: 97, descriptor: d, samples: samples, showsLabels: true), CGSize(width: 200, height: 40), "scale")
        expectDrawn(ScaleBar(value: -61, range: -90 ... -30, thresholds: [.init(-70, .caution), .init(-80, .warning)],
                             floorValue: -92), CGSize(width: 200, height: 30), "signed scale")
        expectDrawn(DVFSLadder(table: [912, 2000, 4464], mhz: nil), CGSize(width: 60, height: 120), "idle ladder")
        expectDrawn(Complication(reading: ComplicationReading(label: "Thermal", descriptor: d, value: 99, samples: samples),
                                 selected: true, onSelect: {}) { TagLabel("Heavy") },
                    CGSize(width: 160, height: 160), "complication at caution")
        expectDrawn(DieSensorStrip(values: (0..<24).map { 28 + Double($0) / 4 }, trail: nil, selected: false) {},
                    CGSize(width: 400, height: 140), "die sensors")
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func showcasePagesDrawAtTheDefaultSizeAndNarrow() async throws {
        let (h, model) = rig()
        for page in [TelemetryPage.overview, .category(.power), .category(.thermal), .category(.compute)] {
            model.select(page: page)
            KitFixtures.fillTrails(h.hub)
            expectDrawn(TelemetryRootView(model: model), CGSize(width: 1040, height: 680), "\(page.code) at 1040")
            expectDrawn(TelemetryRootView(model: model), CGSize(width: 780, height: 560), "\(page.code) at 780")
            await Task.yield()
        }
        model.shutDown()
    }
}
