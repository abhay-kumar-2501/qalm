import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

/// "Pin to menu bar" and "Pin to Island" (spec 7.3): the pure rules and the model's wiring.
@MainActor @Suite struct PinTests {
    // MARK: Rules

    @Test func pinningSeedsTheDefaultsThenAppends() {
        let first = TelemetryPins.togglingReadout("cpu.load.total", stored: [])
        #expect(first.map(\.metric) == ReadoutPin.defaults.map(\.metric) + ["cpu.load.total"])
        #expect(first.last?.format == .bare)
        #expect(TelemetryPins.isPinnedToReadout("cpu.load.total", stored: first))
    }

    @Test func aDefaultFieldCountsAsPinnedAndUnpinningKeepsTheOthers() {
        #expect(TelemetryPins.isPinnedToReadout("battery.percent", stored: []))
        let next = TelemetryPins.togglingReadout("battery.percent", stored: [])
        #expect(next.map(\.metric) == ["power.systemLoad", "thermal.soc.max"])
        #expect(next.first?.chargingSubstitute == "battery.power")
        #expect(!TelemetryPins.isPinnedToReadout("battery.percent", stored: next))
    }

    @Test func aFullReadoutReplacesItsLastField() {
        let full = [ReadoutPin(metric: "a.a"), ReadoutPin(metric: "b.b"), ReadoutPin(metric: "c.c"), ReadoutPin(metric: "d.d")]
        let next = TelemetryPins.togglingReadout("e.e", stored: full)
        #expect(next.map(\.metric) == ["a.a", "b.b", "c.c", "e.e"])
    }

    @Test func islandPinWritesTheRightGlyphAndTogglesBack() {
        let glyphs = IslandIdleGlyphs(left: "cpu.load.perCore", right: nil)
        let pinned = TelemetryPins.togglingIsland("thermal.soc.max", glyphs: glyphs)
        #expect(pinned == IslandIdleGlyphs(left: "cpu.load.perCore", right: "thermal.soc.max"))
        #expect(TelemetryPins.isPinnedToIsland("thermal.soc.max", glyphs: pinned))
        #expect(TelemetryPins.togglingIsland("thermal.soc.max", glyphs: pinned) == glyphs)
    }

    @Test func onlyNumbersArePinnable() {
        let d = FakeSensorHub.descriptor("battery.power", unit: .watts)
        #expect(TelemetryPins.canPin(d, latest: MetricReading(id: "battery.power", value: .number(1))))
        #expect(TelemetryPins.canPin(d, latest: nil))
        #expect(!TelemetryPins.canPin(d, latest: MetricReading(id: "battery.power", value: .text("x"))))
        #expect(!TelemetryPins.canPin(FakeSensorHub.descriptor("network.vpn"), latest: nil))
    }

    // MARK: Model

    @Test func theInspectorButtonsWriteTheSharedSettings() {
        let rig = ModelTests.Rig()
        rig.hub.publish("battery.power", .number(21.56))
        rig.model.open()
        rig.model.select("battery.power")
        #expect(rig.model.canPinSelection)
        #expect(!rig.model.selectionPinnedToReadout)
        rig.model.toggleReadoutPin()
        #expect(rig.harness.settings.get(.readoutPinnedFields).last?.metric == "battery.power")
        #expect(rig.model.selectionPinnedToReadout)
        rig.model.toggleIslandPin()
        #expect(rig.harness.settings.get(.islandIdleGlyphs).right == "battery.power")
        #expect(rig.model.selectionPinnedToIsland)
        // A change made elsewhere (the Island's pane) shows up too.
        rig.harness.settings.set(.islandIdleGlyphs, IslandIdleGlyphs())
        #expect(!rig.model.selectionPinnedToIsland)
        rig.model.shutDown()
    }

    @Test func textMetricsCannotBePinned() {
        let rig = ModelTests.Rig()
        rig.hub.publish("network.vpn", .flag(true))
        rig.model.open()
        rig.model.select("network.vpn")
        #expect(!rig.model.canPinSelection)
        rig.model.toggleReadoutPin()
        #expect(rig.harness.settings.get(.readoutPinnedFields).isEmpty)
    }
}
