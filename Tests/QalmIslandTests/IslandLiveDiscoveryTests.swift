import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The live Island when the sensor hub discovers its probes after the Island started (the app
/// starts every feature before discovery lands): charging, volume and brightness still reach it,
/// the time to full is never stale, and it costs nothing extra while idle.
@MainActor @Suite struct IslandLiveDiscoveryTests {
    /// A hub whose catalogue is empty when the Island starts, as the live hub's is.
    let h = IslandHarness(catalog: [])

    var surface: FakeSurface { h.surfaces.live[0] }
    var notch: CGRect { CGRect(x: 646, y: 924, width: 179, height: 32) }

    /// Room on both sides of the notch for wings.
    func makeRoom() {
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
    }

    /// Discovery lands: the catalogue appears and the probes' first values are delivered.
    func discover(_ initial: [MetricReading] = []) {
        h.hub.catalog = islandDescriptors()
        h.hub.publish(initial)
    }

    // MARK: Charging

    @Test func chargingShowsWingsEvenWhenDiscoveryLandsAfterStart() throws {
        makeRoom()
        let controller = h.makeController()
        controller.start()
        #expect(controller.content.presentation.isIdle)
        discover([MetricReading(id: "power.source", value: .text("AC")),
                  MetricReading(id: "battery.isCharging", value: .flag(true)),
                  MetricReading(id: "battery.percent", value: .number(82))])
        #expect(controller.content.presentation.primary?.id == "power.charging")
        guard case .wings = surface.display.mode else {
            Issue.record("expected wings beside the notch, got \(surface.display.mode)")
            return
        }
        let face = try #require(controller.content.collapsedFace)
        #expect(face.battery?.tint == .green)                    // green battery glyph on the left
        #expect(face.value == .text("82%"))                      // one short value on the right
        #expect(face.detail == nil)                              // no second line beside the notch
        controller.stop()
    }

    @Test func catalogueChangesNeverDuplicateSubscriptions() {
        let controller = h.makeController()
        controller.start()
        let before = h.hub.activeSubscriptions.count
        #expect(before > 0)                                      // subscribed before discovery
        discover()
        #expect(h.hub.activeSubscriptions.count == before)
        h.hub.catalog = islandDescriptors()                      // a rediscovery
        #expect(h.hub.activeSubscriptions.count == before)
        controller.stop()
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(controller.diagnostics == .off)
    }

    // MARK: Volume and brightness

    @Test func volumeAndBrightnessReachTheIslandAfterLateDiscovery() {
        h.settings.set(.levelsPlacement, .island)   // "In the Island": the Island's own readouts
        makeRoom()
        let controller = h.makeController()
        controller.start()
        discover([MetricReading(id: "audio.output.volume", value: .number(50)),
                  MetricReading(id: "display.brightnessEvents", value: .vector([400, 50]))])
        #expect(h.hub.activeDemand(for: "display.brightnessEvents") == .event)   // the watch runs
        #expect(controller.content.presentation.isIdle)                          // first values: no change
        h.hub.publish("audio.output.volume", .number(62))
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        #expect(controller.content.collapsedFace?.level == 0.62)
        h.scheduler.advance(by: 2)
        #expect(controller.content.presentation.isIdle)
        h.hub.publish("display.brightnessEvents", .vector([420, 55]))
        #expect(controller.content.presentation.primary?.id == "display.brightness")
        #expect(controller.content.collapsedFace?.level == 0.55)
        controller.stop()
    }

    // MARK: Time to full

    @Test func estimatingShowsEstimatingNeverAStaleTime() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let hub = FakeSensorHub(catalog: islandDescriptors())
        func state() -> IslandBatteryState {
            IslandController.batteryState(hub: hub, power: h.power, critical: false, details: false)
        }
        // On battery: 6 h 10 min left.
        hub.publish([MetricReading(id: "battery.percent", value: .number(96), date: t0),
                     MetricReading(id: "battery.isCharging", value: .flag(false), date: t0),
                     MetricReading(id: "power.source", value: .text("Battery"), date: t0),
                     MetricReading(id: "battery.timeRemaining", value: .number(6 * 3600 + 10 * 60), date: t0)])
        #expect(state().stateText == "On battery · 6 h 10 min left")
        // Plugged in: the old time to empty must not read as a time to full.
        hub.publish([MetricReading(id: "battery.isCharging", value: .flag(true), date: t0 + 1),
                     MetricReading(id: "power.source", value: .text("AC"), date: t0 + 1)])
        #expect(state().timeEstimating)
        #expect(state().stateText == "Charging · Estimating…")
        // macOS still estimating: the probe says so explicitly.
        hub.publish("battery.timeRemaining", .text(HUDFormat.estimatingText), date: t0 + 2)
        #expect(state().stateText == "Charging · Estimating…")
        #expect(state().timeText == "Estimating…")
        // The estimate arrives.
        hub.publish("battery.timeRemaining", .number(26 * 60), date: t0 + 3)
        #expect(state().stateText == "Charging · 26 min to full")
    }

    @Test func chargingActivityRowsSayEstimatingNotAStaleTime() throws {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        makeRoom()
        let controller = h.makeController()
        controller.start()
        discover([MetricReading(id: "battery.timeRemaining", value: .number(22200), date: t0),
                  MetricReading(id: "battery.isCharging", value: .flag(false), date: t0),
                  MetricReading(id: "battery.percent", value: .number(96), date: t0)])
        h.hub.publish([MetricReading(id: "battery.isCharging", value: .flag(true), date: t0 + 1)])
        let charging = try #require(h.activities.current.first { $0.id == "power.charging" })
        let full = try #require(charging.rows.first { $0.label == "Full in" })
        #expect(full.value == "Estimating…")
        controller.stop()
    }

    // MARK: Budget and shape

    @Test func idleStartsNoTimerAndWingsStaySymmetricAndOnWholePoints() throws {
        makeRoom()
        let controller = h.makeController()
        controller.start()
        discover()
        #expect(h.scheduler.pending == 0)                        // idle: no one-shot
        #expect(h.hub.load.timedTiers.isEmpty)                   // idle: no timed sampling
        #expect(controller.diagnostics.oneShotsPending == 0)
        h.hub.publish([MetricReading(id: "battery.isCharging", value: .flag(true)),
                       MetricReading(id: "battery.percent", value: .number(9))])
        // An ongoing activity has no deadline: the only one-shot is the 2 s re-read while it shows (C1).
        #expect(h.scheduler.pending == 1 && !surface.display.mode.isClosed)
        #expect(h.hub.load.timedTiers.isEmpty)
        let rect = surface.display.geometry.rect(for: surface.display.mode)
        #expect(rect.width > notch.width)                        // grows horizontally
        #expect(rect.maxY == notch.maxY)                         // from the top of the screen
        #expect(notch.minX - rect.minX == rect.maxX - notch.maxX)   // symmetric to the notch
        #expect(rect.minX == rect.minX.rounded() && rect.width == rect.width.rounded())
        #expect(controller.content.collapsedFace?.battery?.tint == .red)   // very low, charging
        controller.stop()
    }
}

/// `HUDFormat.durationText`: the time to full or remaining in plain words.
@Suite struct DurationTextTests {
    @Test func plainMinutesAndHours() {
        #expect(HUDFormat.durationText(seconds: 0) == "0 min")
        #expect(HUDFormat.durationText(seconds: 59) == "1 min")
        #expect(HUDFormat.durationText(seconds: 26 * 60) == "26 min")
        #expect(HUDFormat.durationText(seconds: 65 * 60) == "1 h 5 min")
        #expect(HUDFormat.durationText(seconds: 6 * 3600 + 10 * 60) == "6 h 10 min")
        #expect(HUDFormat.durationText(seconds: 6 * 3600) == "6 h")
        #expect(HUDFormat.durationText(seconds: .nan) == "--")
        #expect(HUDFormat.durationText(seconds: -60) == "--")
    }
}

/// Notices in the expanded Island (the "readout moved" notice the user saw truncated in the value
/// slot), and the readout's text staying in the wings while a notice is only a badge.
@MainActor @Suite struct IslandNoticeLayoutTests {
    let h = IslandHarness()

    static let message = "Your menu bar is too full to show it. Hide an icon or choose fewer readings in Settings."

    /// The shape NoticeCenter posts: an ongoing `.notice` activity, the message as its subtitle.
    func notice(_ message: String = message) -> Activity {
        Activity(id: "notice.readout.full", kind: .notice, lifetime: .ongoing,
                 glyph: ActivityGlyph(symbol: "exclamationmark.triangle", tint: .caution), readout: .none,
                 title: "Readout moved to the Island", subtitle: message)
    }

    @Test func aNoticeReadsTitleThenWrappedMessageAndLeavesTheValueSlotEmpty() throws {
        let face = IslandFace(notice())
        #expect(face.isNotice)
        #expect(face.title == "Readout moved to the Island")
        #expect(face.subtitle == Self.message)
        #expect(face.value == .none)                             // never the big trailing value
        let width = IslandExpandedLayout.messageWidth(shapeWidth: 419, ear: 12)
        let lines = IslandText.lines(Self.message, width: width)
        #expect(lines == 2)                                      // wraps, not one truncated line
        #expect(IslandText.lines("Claude answered.", width: width) == 1)
        #expect(IslandText.lines(String(repeating: Self.message + " ", count: 4), width: width)
            == IslandConstants.maxMessageLines)                  // capped
        var short = face
        short.subtitle = "Claude answered."
        let oneLine = IslandText.expandedLayout(face: short, readout: false, trayRows: 0, actions: true, topInset: 32,
                                                shapeWidth: 419, ear: 12)
        let wrapped = IslandText.expandedLayout(face: face, readout: false, trayRows: 0, actions: true, topInset: 32,
                                                shapeWidth: 419, ear: 12)
        #expect(wrapped.height > oneLine.height)                 // the Island grows for the message
        #expect(wrapped.height <= IslandConstants.expandedMaxHeight)
    }

    @Test func theExpandedIslandGrowsForALongNotice() throws {
        let controller = h.makeController()
        controller.start()
        // As NoticeCenter posts it: with its Dismiss button (C12).
        var long = notice()
        long.actions = [ActivityAction(id: Notice.dismissActionID, title: "Dismiss", symbol: "") {}]
        h.activities.post(long)
        let surface = h.surfaces.live[0]
        #expect(surface.last?.mode.isExpanded == false)          // a notice never opens it by itself
        surface.openCard()
        guard case .expanded(let height, let side, _) = try #require(surface.last).mode else {
            Issue.record("a click should open the Island")
            return
        }
        let layout = controller.content.expandedLayout(topInset: surface.display.geometry.neckHeight, shapeWidth: surface.display.geometry.expandedShapeWidth(side: side), ear: 12)
        #expect(height == layout.height)                         // the rows the view draws
        // The same layout with a one-line message (no quick actions under a notice, C12).
        var short = try #require(controller.content.expandedFace)
        short.subtitle = "Claude answered."
        let plain = IslandText.expandedLayout(face: short, readout: false, trayRows: 0,
                                              actions: !controller.content.actions.isEmpty, topInset: surface.display.geometry.neckHeight,
                                              shapeWidth: surface.display.geometry.expandedShapeWidth(side: side), ear: 12)
        #expect(height > plain.height)
        #expect(controller.content.expandedFace?.value == IslandFace.Value.none)
        controller.stop()
    }

    @Test func noticeKindActivitiesWithAValueKeepIt() {
        for (id, text) in [("notice.copied", "Copied"), ("script.done", "Done"), ("ambient.alert", "ALERT")] {
            let face = IslandFace(Activity(id: id, kind: .notice, lifetime: .transient(seconds: 3),
                                           glyph: ActivityGlyph(symbol: "checkmark"), readout: .text(text),
                                           title: "Title", subtitle: "Details"))
            #expect(!face.isNotice)
            #expect(face.value == .text(text))
            #expect(face.subtitle == "Details")
        }
    }

    @Test func keepAwakeStillShowsWhileTheReadoutIsInTheIsland() {
        let controller = h.makeController()
        controller.fallbackText = "41°"
        controller.start()
        h.activities.post(Activity(id: "keepAwake.active", kind: .keepAwake, lifetime: .ongoing,
                                   glyph: ActivityGlyph(symbol: "cup.and.saucer.fill"), readout: .text("1:00"),
                                   title: "Keep awake"))
        #expect(controller.content.presentation.primary?.id == "keepAwake.active")
        #expect(controller.content.collapsedFace?.title == "Keep awake")
        controller.stop()
    }

    @Test func anEmptyInterimCatalogueIsIgnored() {
        let controller = h.makeController()
        controller.start()
        h.hub.publish([MetricReading(id: "battery.isCharging", value: .flag(true)),
                       MetricReading(id: "battery.percent", value: .number(50))])
        #expect(controller.content.presentation.primary?.id == "power.charging")
        let subscriptions = h.hub.activeSubscriptions.count
        h.hub.catalog = []                                       // "Try again": empty first
        #expect(controller.content.presentation.primary?.id == "power.charging")   // no flicker
        h.hub.catalog = islandDescriptors()
        #expect(controller.content.presentation.primary?.id == "power.charging")
        #expect(h.hub.activeSubscriptions.count == subscriptions)
        controller.stop()
    }

    @Test func theReadoutStaysInTheWingsWhileTheNoticeIsOnlyABadge() throws {
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.fallbackText = "41°"
        controller.start()
        h.activities.post(notice())
        h.scheduler.advance(by: 8)                               // the notice's peek ends: a badge now
        #expect(controller.content.presentation.primary?.id == "notice.readout.full")
        let face = try #require(controller.content.collapsedFace)
        #expect(face.value == .text("41°"))                      // the readout, not the notice
        guard case .wings = h.surfaces.live[0].display.mode else {
            Issue.record("expected the readout in the wings, got \(h.surfaces.live[0].display.mode)")
            return
        }
        controller.stop()
    }
}
