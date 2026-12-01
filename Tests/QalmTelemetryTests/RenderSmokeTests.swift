import AppKit
import QalmCore
import SwiftUI
import Testing
@testable import QalmTelemetry

/// Hosts the real dashboard view offscreen and draws every page: a crash or an empty view fails.
/// Needs a window server, so it is skipped on CI runners (CONTRIBUTING.md).
///
/// Drawing is synchronous main-actor work (about 6 s for all pages, far more on a loaded
/// machine), and every `@MainActor` test of the bundle shares that actor. The test yields after
/// each page so it never holds the main actor for more than one draw.
@MainActor @Suite struct RenderSmokeTests {
    nonisolated static var onCI: Bool { ProcessInfo.processInfo.environment["CI"] != nil }

    func drawn(_ model: TelemetryModel) throws -> NSBitmapImageRep {
        let view = TelemetryRootView(model: model).frame(width: 960, height: 620).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 620)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    func distinctColours(_ rep: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 7) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        return seen.count
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func everyPageDrawsWithAndWithoutData() async throws {
        for withData in [true, false] {
            let h = Harness(catalog: withData ? Catalog.small : [])
            if withData {
                h.hub.publish("battery.power", .number(21.5)); h.hub.publish("battery.percent", .number(82))
                h.hub.publish("cpu.load.total", .number(18)); h.hub.publish("cpu.load.perCore", .vector([10, 40, 22]))
                h.hub.publish("system.model", .text("Mac16,12")); h.hub.publish("network.vpn", .flag(true))
            }
            let hub = h.hub
            let provider: @MainActor () -> any SensorHubProviding = { hub }
            let model = TelemetryModel(
                sampler: TelemetrySampler(hub: provider),
                network: NetworkTestModel(runner: FakeRunner(.hang), hub: provider, confirm: h.confirm, activities: h.activities),
                advisor: ChargeTracker(hub: provider, settings: h.settings, activities: h.activities, openBatterySettings: {}),
                settings: h.settings, pasteboard: RecordingPasteboard(), displayModes: FakeDisplayModes(),
                spec: { SpecCardData.build(hub: hub) })
            model.open()
            for page in withData ? TelemetryPage.all : [.overview, .category(.power), .category(.connectivity)] {
                model.select(page: page)
                #expect(distinctColours(try drawn(model)) > 8, "page \(page.code) drew nothing (data: \(withData))")
                await Task.yield()
            }
            model.exportPresented = true
            #expect(distinctColours(try drawn(model)) > 8)
            model.shutDown()
            #expect(hub.activeSubscriptions.isEmpty)
        }
    }
}
