import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The battery glyph: colour priority, fill, overlay, text; and the controller keeping it live.
@MainActor @Suite struct IslandBatteryTests {
    func state(_ percent: Double?, charging: Bool = false, ac: Bool = false, lowPower: Bool = false,
               critical: Bool = false) -> IslandBatteryState {
        var s = IslandBatteryState()
        s.percent = percent
        s.charging = charging
        s.onAC = ac
        s.lowPowerMode = lowPower
        s.critical = critical
        return s
    }

    @Test func colourPriorityIsRedThenYellowThenGreenThenWhite() {
        // Red beats everything: very low or critical.
        #expect(state(8, charging: true, ac: true, lowPower: true).tint == .red)
        #expect(state(10).tint == .red)
        #expect(state(60, critical: true).tint == .red)
        // Yellow: Low Power Mode, even on AC.
        #expect(state(60, charging: true, ac: true, lowPower: true).tint == .yellow)
        #expect(state(60, lowPower: true).tint == .yellow)
        // Green: on AC, charging, held or full.
        #expect(state(60, charging: true, ac: true).tint == .green)
        #expect(state(80, ac: true).tint == .green)
        #expect(state(100, ac: true).tint == .green)
        // White on battery.
        #expect(state(60).tint == .white)
        #expect(state(nil).tint == .white)
    }

    @Test func lowOnBatteryKeepsWhiteWithARedEdge() {
        #expect(state(15).tint == .white)
        #expect(state(15).lowEdge)
        #expect(!state(25).lowEdge)
        #expect(!state(15, ac: true).lowEdge)          // green on AC, no edge
        #expect(!state(5).lowEdge)                       // already red
    }

    @Test func fillIsProportionalToTheExactPercentage() {
        #expect(state(82).fillFraction == 0.82)
        #expect(state(82.5).fillFraction == 0.825)
        #expect(state(0).fillFraction == 0)
        #expect(state(100).fillFraction == 1)
        #expect(state(140).fillFraction == 1)
        #expect(state(-3).fillFraction == 0)
        #expect(state(nil).fillFraction == 0)
        #expect(state(.nan).fillFraction == 0)
    }

    @Test func boltWhileChargingPlugOnACOtherwiseNothing() {
        #expect(state(50, charging: true, ac: true).overlay == .bolt)
        #expect(state(80, ac: true).overlay == .plug)     // optimised hold or full
        #expect(state(50).overlay == .none)
    }

    @Test func textsAreExactAndSentenceCase() {
        var s = state(82.4, charging: true, ac: true)
        s.timeRemaining = 41 * 60
        s.adapterWatts = 67
        s.systemWatts = 12.44
        s.cycles = 412
        s.health = 91.2
        #expect(s.percentText == "82%")
        #expect(s.timeText == "41 min")
        #expect(s.stateText == "Charging · 41 min to full")
        #expect(s.detailLine == "67 W adapter · Using 12.4 W · 412 cycles · Health 91%")
        var b = state(55, lowPower: true)
        b.timeRemaining = 3 * 3600 + 5 * 60
        #expect(b.stateText == "On battery · 3 h 5 min left · Low Power Mode")
        #expect(state(100, ac: true).stateText == "Charged")
        #expect(state(80, ac: true).stateText == "On power adapter")
        #expect(state(80).timeText == nil)
    }

    @Test func powerActivitiesDrawTheBatteryFace() {
        let content = IslandContentModel()
        content.battery = state(64, charging: true, ac: true)
        var arbiter = IslandArbiter()
        arbiter.post(Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 4),
                              glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("67 W"), title: "Charger connected"),
                     now: t0)
        content.presentation = arbiter.presentation()
        let face = content.collapsedFace
        #expect(face?.battery?.tint == .green)
        #expect(face?.value == .text("64%"))
        #expect(face?.title == "Charger connected")
        #expect(face?.batteryEntrance == .charge)         // the charge sweep on connect
        let wing = IslandText.wingContent(face!)
        #expect(wing.left == IslandSymbolView.width(battery: true))
    }

    // MARK: Live in the controller

    @Test func lowPowerModeToggleTriggersAPeekAndTurnsTheBatteryYellow() {
        let h = IslandHarness()
        h.hub.publish("battery.percent", .number(64))
        let controller = h.makeController()
        controller.start()
        #expect(controller.content.battery.tint == .green)     // the fake power source is AC
        h.power.isLowPowerMode = true
        #expect(controller.content.battery.tint == .yellow)
        #expect(controller.content.presentation.primary?.id == "power.lowPower")
        #expect(controller.content.collapsedFace?.battery?.tint == .yellow)
        h.scheduler.advance(by: IslandConstants.lowPowerSeconds)
        #expect(controller.content.presentation.isIdle)
        h.power.isLowPowerMode = false
        #expect(controller.content.battery.tint == .green)
        controller.stop()
    }

    @Test func plugAndUnplugUpdateTheColourLive() {
        let h = IslandHarness()
        h.hub.publish("battery.percent", .number(64))
        h.hub.publish("power.source", .text("Battery"))
        let controller = h.makeController()
        controller.start()
        #expect(controller.content.battery.tint == .white)
        h.hub.publish([MetricReading(id: "power.source", value: .text("AC")),
                       MetricReading(id: "battery.isCharging", value: .flag(true))])
        h.scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(controller.content.battery.tint == .green)
        #expect(controller.content.battery.overlay == .bolt)
        #expect(controller.content.presentation.primary.map { IslandContentModel.isBatteryActivity($0.id) } == true)
        h.hub.publish([MetricReading(id: "power.source", value: .text("Battery")),
                       MetricReading(id: "battery.isCharging", value: .flag(false))])
        h.scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(controller.content.battery.tint == .white)
        #expect(controller.content.presentation.primary?.id == "power.plug")   // the unplug peek
        controller.stop()
    }
}
