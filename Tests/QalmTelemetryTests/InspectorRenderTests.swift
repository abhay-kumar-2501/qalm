import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmTelemetry

/// Data set ups for the inspector and table renders: a dashboard model over the fake hub with
/// ten minutes of history, opened and showing the scenario's metric.
@MainActor struct InspectorScenario {
    enum Kind: String, CaseIterable { case ranged, rich, vector, identifying, text, none }

    let harness: Harness
    let model: TelemetryModel

    static let richPower = MetricDescriptor(
        id: "battery.power", category: .power, title: "Battery power", shortLabel: "BATT", unit: .watts,
        source: .undocumentedKey("IORegistry AppleSmartBattery Voltage × InstantAmperage"), maxDemand: .fast,
        range: -30...30, warnAbove: 25, fractionDigits: 1, keepsHistory: true,
        note: "Positive while charging, negative while the battery supplies the system.")

    static var catalog: [MetricDescriptor] {
        [richPower, titled(Catalog.percent, "Battery charge"), titled(Catalog.cpu, "CPU load"), titled(Catalog.cores, "Per-core load"),
         titled(Catalog.serial, "Serial number"), titled(Catalog.model, "Model"), titled(Catalog.chip, "Chip"), titled(Catalog.vpn, "VPN"),
         titled(Catalog.descriptor("battery.voltage", .volts, digits: 2), "Battery voltage"),
         titled(Catalog.descriptor("battery.amperage", .milliamperes, digits: 0), "Battery current"),
         titled(Catalog.descriptor("battery.cellImbalance", .volts, digits: 3), "Cell imbalance"),
         titled(Catalog.descriptor("cpu.coreMap", history: false), "Core map"),
         titled(Catalog.descriptor("thermal.soc.max", .celsius, warnAbove: 95, criticalAbove: 105), "SoC hottest")]
    }

    /// The descriptor with a readable title, as the live probes declare them.
    static func titled(_ d: MetricDescriptor, _ title: String) -> MetricDescriptor {
        MetricDescriptor(id: d.id, category: d.category, title: title, shortLabel: d.shortLabel, unit: d.unit, source: d.source,
                         maxDemand: d.maxDemand, range: d.range, warnAbove: d.warnAbove, criticalAbove: d.criticalAbove,
                         warnBelow: d.warnBelow, criticalBelow: d.criticalBelow, fractionDigits: d.fractionDigits,
                         keepsHistory: d.keepsHistory, isIdentifying: d.isIdentifying, note: d.note)
    }

    init(_ kind: Kind, now: Date = Date()) {
        let h = Harness(catalog: Self.catalog)
        let hub = h.hub
        func wave(_ id: MetricID, base: Double, amplitude: Double, count: Int = 590) {
            let samples = (0..<count).map { i -> MetricSample in
                let t = Double(i)
                let v = base + amplitude * sin(t / 47) + amplitude * 0.35 * sin(t / 9) + (i > 420 ? amplitude * 0.6 : 0)
                return MetricSample(date: now.addingTimeInterval(-Double(count - i)), value: v)
            }
            hub.setHistory(id, samples)
            hub.publish([MetricReading(id: id, value: .number(samples.last?.value ?? base), date: now.addingTimeInterval(-0.4))])
        }
        wave("battery.power", base: 6, amplitude: 11)
        wave("battery.percent", base: 62, amplitude: 9)
        wave("cpu.load.total", base: 22, amplitude: 12)
        wave("battery.voltage", base: 12.4, amplitude: 0.2)
        wave("battery.amperage", base: 480, amplitude: 900)
        wave("battery.cellImbalance", base: 0.008, amplitude: 0.002)
        hub.publish("cpu.coreMap", .text("E 0–5 · P 6–9"))
        hub.publish("cpu.load.perCore", .vector([12, 8, 30, 5, 18, 9, 64, 41, 77, 22]))
        hub.publish("system.serial", .text("••••"))
        hub.publish("system.model", .text("MacBook Air (13-inch, M4, 2025)"))
        hub.onDemand["system.serial"] = .reveal
        let model = makeInspectorModel(h)
        model.open()
        switch kind {
        case .ranged: model.navigate(to: "battery.percent")
        case .rich: model.navigate(to: "battery.power")
        case .vector: model.navigate(to: "cpu.load.perCore")
        case .identifying: model.navigate(to: "system.serial")
        case .text: model.navigate(to: "system.model")
        case .none: model.select(page: .category(.power))
        }
        harness = h
        self.model = model
    }
}

/// Offscreen drawing in an NSHostingView inside a borderless window, in a chosen appearance.
@MainActor enum OffscreenRender {
    static func draw<V: View>(_ view: V, size: CGSize, dark: Bool) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil
        return rep
    }

    static func distinctColours(_ rep: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 5) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        return seen.count
    }
}

/// Every inspector variant and the table draw something in light and dark (a crash or an empty
/// view fails). Needs a window server, so skipped on CI.
@MainActor @Suite struct InspectorRenderTests {
    nonisolated static var onCI: Bool { ProcessInfo.processInfo.environment["CI"] != nil }

    @Test(.disabled(if: InspectorRenderTests.onCI, "needs a window server"))
    func inspectorDrawsEveryVariant() async throws {
        for kind in InspectorScenario.Kind.allCases {
            let scenario = InspectorScenario(kind)
            if kind != .none { #expect(scenario.model.selectedModel != nil, "\(kind) selected nothing") }
            for dark in [false, true] {
                let rep = try OffscreenRender.draw(InspectorView(model: scenario.model), size: CGSize(width: 300, height: 760), dark: dark)
                #expect(OffscreenRender.distinctColours(rep) > 8, "inspector \(kind) drew nothing (dark: \(dark))")
                await Task.yield()
            }
            scenario.model.shutDown()
        }
    }

    @Test(.disabled(if: InspectorRenderTests.onCI, "needs a window server"))
    func inspectorDrawsInIncreasedContrastAndWithoutData() async throws {
        let scenario = InspectorScenario(.rich)
        let rep = try OffscreenRender.draw(InspectorView(model: scenario.model).environment(\._colorSchemeContrast, .increased),
                                           size: CGSize(width: 300, height: 760), dark: false)
        #expect(OffscreenRender.distinctColours(rep) > 8)
        scenario.model.shutDown()
        // A metric with no reading and no history (the catalogue lists it, nothing arrived).
        let empty = InspectorScenario(.none)
        empty.model.navigate(to: "thermal.soc.max")
        #expect(empty.model.selectedModel?.reading == nil)
        let rep2 = try OffscreenRender.draw(InspectorView(model: empty.model), size: CGSize(width: 300, height: 600), dark: true)
        #expect(OffscreenRender.distinctColours(rep2) > 8)
        empty.model.shutDown()
    }

    @Test(.disabled(if: InspectorRenderTests.onCI, "needs a window server"))
    func tableDrawsInLightAndDark() async throws {
        let scenario = InspectorScenario(.rich)
        scenario.model.viewMode = .table
        for dark in [false, true] {
            let rep = try OffscreenRender.draw(MetricTable(model: scenario.model), size: CGSize(width: 760, height: 360), dark: dark)
            #expect(OffscreenRender.distinctColours(rep) > 8, "table drew nothing (dark: \(dark))")
            await Task.yield()
        }
        // The whole window in Table mode, and a filter that matches nothing.
        let root = try OffscreenRender.draw(TelemetryRootView(model: scenario.model), size: CGSize(width: 1040, height: 680), dark: false)
        #expect(OffscreenRender.distinctColours(root) > 8)
        scenario.model.setFilter("zzzz-nothing")
        let empty = try OffscreenRender.draw(MetricTable(model: scenario.model), size: CGSize(width: 760, height: 360), dark: true)
        #expect(OffscreenRender.distinctColours(empty) > 2)
        scenario.model.shutDown()
        #expect(scenario.harness.hub.activeSubscriptions.isEmpty)
    }

    @Test func tableSubscribesExactlyThePage() {
        let scenario = InspectorScenario(.rich)
        let model = scenario.model
        let before = scenario.harness.hub.activeSubscriptions
        model.viewMode = .table
        // Switching mode changes no subscription; the table lists the page's metrics.
        #expect(scenario.harness.hub.activeSubscriptions == before)
        let subscribed = Set(before.flatMap(\.ids))
        #expect(Set(model.reticleIDs).isSubset(of: subscribed))
        model.shutDown()
    }
}
