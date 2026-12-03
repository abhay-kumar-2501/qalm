import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmTelemetry

/// Renders the dashboard and the kit views with plausible fixture data to PNG files for design
/// review (`QALM_TELEMETRY_SNAPSHOTS=<dir> scripts/test.sh --filter TelemetrySnapshotRenders`).
/// Off unless the variable is set; it asserts nothing about pixels. Files are drawn at 1x so
/// each stays small enough to commit. `scripts/render.sh --baseline` also runs `renderPages`,
/// writing `baseline/telemetry/telemetry-<page>-<variant>.png` through the render kit at 2x.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_TELEMETRY_SNAPSHOTS"] != nil
                           || Render.baselineEnabled))
struct TelemetrySnapshotRenders {
    var directory: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_TELEMETRY_SNAPSHOTS"] ?? ".")
    }

    static var legacy: Bool { ProcessInfo.processInfo.environment["QALM_TELEMETRY_SNAPSHOTS"] != nil }

    func write(_ rep: NSBitmapImageRep?, _ name: String) throws {
        guard Self.legacy else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let png = rep?.representation(using: .png, properties: [:]) else {
            Issue.record("render failed: \(name)")
            return
        }
        try png.write(to: directory.appendingPathComponent("telemetry-\(name).png"))
    }

    func rig() -> (Harness, TelemetryModel) {
        let h = Harness(catalog: KitFixtures.catalog())
        KitFixtures.populate(h.hub)
        let model = KitFixtures.model(h)
        return (h, model)
    }

    @Test func renderPages() throws {
        let pages: [(TelemetryPage, String, CGFloat, [Bool])] = [
            (.overview, "overview", 760, [false, true]),
            (.category(.power), "battery-power", 1240, [false]),
            (.category(.thermal), "thermal", 1000, [true]),
            (.category(.compute), "cpu-gpu", 1180, [false]),
        ]
        for (page, name, height, appearances) in pages {
            let (h, model) = rig()
            model.select(page: page)
            KitFixtures.fillTrails(h.hub)
            model.select(page.category == .power ? "battery.power" : nil)
            try Render.baseline(TelemetryRootView(model: model), id: .telemetry, state: name,
                                size: CGSize(width: 1040, height: height), maxBytes: 1_200_000)
            for dark in appearances where Self.legacy {
                let rep = KitFixtures.draw(TelemetryRootView(model: model), size: CGSize(width: 1040, height: height), dark: dark)
                try write(rep, "\(name)-\(dark ? "dark" : "light")")
            }
            model.shutDown()
        }
    }

    @Test func renderKitViews() throws {
        guard Self.legacy else { return }
        let (h, model) = rig()
        model.select(page: .category(.compute))
        KitFixtures.fillTrails(h.hub)
        model.select(page: .category(.thermal))
        KitFixtures.fillTrails(h.hub)
        let reader = HeroReader(model: model)
        let card = { (v: AnyView) in v.padding(NativeMetrics.padding) }
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try write(KitFixtures.draw(card(AnyView(PowerFlowCard(model: model))), size: CGSize(width: 620, height: 310), dark: dark),
                      "kit-power-flow-\(suffix)")
            try write(KitFixtures.draw(card(AnyView(ComplicationRow(model: model))), size: CGSize(width: 620, height: 176), dark: dark),
                      "kit-complications-\(suffix)")
            if let trail = model.sampler.trail(for: "cpu.load.perCore") {
                let rows = HeatmapRows.make(map: CoreMapText.parse(reader.value("cpu.coreMap")?.text), count: trail.rows)
                try write(KitFixtures.draw(card(AnyView(CoreHeatmap(trail: trail, rows: rows).nativeCard())),
                                           size: CGSize(width: 560, height: 210), dark: dark), "kit-core-heatmap-\(suffix)")
            }
            try write(KitFixtures.draw(card(AnyView(ComputeHeroDie(model: model))), size: CGSize(width: 290, height: 210), dark: dark),
                      "kit-die-map-\(suffix)")
            try write(KitFixtures.draw(card(AnyView(ThermalHero(model: model))), size: CGSize(width: 600, height: 560), dark: dark),
                      "kit-thermal-map-\(suffix)")
            try write(KitFixtures.draw(card(AnyView(BatteryPackView(reader: reader))), size: CGSize(width: 720, height: 200), dark: dark),
                      "kit-battery-pack-\(suffix)")
        }
        model.shutDown()
    }
}

/// The CPU & GPU page's die map alone, for the snapshot.
private struct ComputeHeroDie: View {
    var model: TelemetryModel
    var body: some View {
        ComputeHero.dieMap(HeroReader(model: model), model: model).nativeCard()
    }
}
