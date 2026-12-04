import AppKit
import Foundation
@testable import QalmCore
import SwiftUI
import Testing
@testable import QalmTelemetry

/// The dashboard window: where it may sit, how it closes, and what stays live while covered.
@MainActor @Suite struct WindowBehaviourTests {
    static let screen = NSRect(x: 0, y: 0, width: 1470, height: 865)
    static let minimum = TelemetryWindowController.minimumSize

    // MARK: Frame clamp

    @Test func aFrameHangingBelowTheScreenIsPulledFullyInside() throws {
        let saved = NSRect(x: 200, y: -408, width: 1040, height: 680)
        let fitted = try #require(TelemetryFrame.clamped(saved, in: [Self.screen], minimum: Self.minimum))
        #expect(fitted.minY >= Self.screen.minY)
        #expect(Self.screen.contains(fitted))
        #expect(fitted.size == saved.size)
    }

    @Test func aFrameAlreadyInsideIsLeftAlone() throws {
        let saved = NSRect(x: 100, y: 100, width: 900, height: 600)
        #expect(TelemetryFrame.clamped(saved, in: [Self.screen], minimum: Self.minimum) == saved)
    }

    @Test func anOversizedFrameShrinksToTheScreenButNotBelowTheMinimum() throws {
        let saved = NSRect(x: -50, y: 700, width: 3000, height: 2000)
        let fitted = try #require(TelemetryFrame.clamped(saved, in: [Self.screen], minimum: Self.minimum))
        #expect(Self.screen.contains(fitted))
        let tiny = NSRect(x: 0, y: 0, width: 300, height: 200)
        let grown = try #require(TelemetryFrame.clamped(tiny, in: [Self.screen], minimum: Self.minimum))
        #expect(grown.width >= Self.minimum.width && grown.height >= Self.minimum.height)
    }

    @Test func aFrameOnNoScreenIsRejectedAndTheMostOverlappedScreenWins() throws {
        let second = NSRect(x: 1470, y: 0, width: 1920, height: 1080)
        #expect(TelemetryFrame.clamped(NSRect(x: 9000, y: 9000, width: 800, height: 600), in: [Self.screen], minimum: Self.minimum) == nil)
        let straddling = NSRect(x: 1300, y: 100, width: 1000, height: 600)   // mostly on the second screen
        let fitted = try #require(TelemetryFrame.clamped(straddling, in: [Self.screen, second], minimum: Self.minimum))
        #expect(second.contains(fitted))
    }

    // MARK: Level and panel

    @Test func theDefaultWindowLevelIsNormalAndFloatingIsStillAChoice() {
        #expect(MemorySettings().get(.telemetryLevel) == .normal)
        #expect(TelemetryWindowLevel.normal.windowLevel == .normal)
        #expect(TelemetryWindowLevel.floating.windowLevel == .floating)
    }

    @Test func theTelemetryPanelHasARealCloseButton() {
        let panel = TelemetryPanel(size: Self.minimum, resizable: true, titled: true)
        #expect(panel.styleMask.contains(.titled))
        #expect(panel.styleMask.contains(.closable))
    }

    // MARK: Close paths

    @Test func escapeClosesTheExportSheetThenClearsTheFilterThenCloses() {
        let rig = ModelTests.Rig()
        let model = rig.model
        var closed = 0
        model.close = { closed += 1 }
        model.exportPresented = true
        model.setFilter("power")
        model.escape()
        #expect(!model.exportPresented)
        #expect(model.isFiltering && closed == 0)
        model.escape()
        #expect(!model.isFiltering && closed == 0)
        model.escape()
        #expect(closed == 1)
    }

    /// The ✕, Close and Esc all go through the model, and the model closes like a user does (fade, focus back).
    @Test func theModelCloseFadesThePanelOutLikeAUserClose() throws {
        let rig = ModelTests.Rig()
        let controller = TelemetryWindowController(context: rig.harness.context, makeModel: { rig.model })
        controller.show()
        defer { controller.tearDown() }
        let panel = try #require(controller.panel)
        panel.animatesFades = true
        rig.model.close()
        #expect(panel.isDismissing)
    }

    @Test func thePanelRoutesEscToTheModelWhateverHasFocus() {
        let panel = TelemetryPanel(size: Self.minimum, resizable: true, titled: true)
        var escapes = 0
        panel.onEscape = { escapes += 1; return true }
        panel.cancelOperation(nil)
        #expect(escapes == 1)
    }

    @Test func commandWIsTheCloseShortcut() {
        #expect(TelemetryRootView.closeKey == "w")
    }

    // MARK: Live while covered

    private func hubWithAudio() -> FakeSensorHub {
        let volume = FakeSensorHub.descriptor("audio.output.volume", unit: .percent, maxDemand: .event)
        return FakeSensorHub(catalog: [volume] + Catalog.small)
    }

    @Test func eventLeavesStayAtEventWhileCoveredAndTimedOnesDropToAmbient() {
        let hub = hubWithAudio()
        let sampler = TelemetrySampler(hub: { hub })
        sampler.show(visible: ["audio.output.volume", "battery.power"])
        sampler.setCovered(true)
        #expect(hub.activeDemand(for: "audio.output.volume") == .event)
        #expect(hub.activeDemand(for: "battery.power") == .ambient)
        #expect(sampler.demand(for: "audio.output.volume") == .event)
        hub.publish("audio.output.volume", .number(62))
        #expect(sampler.model(for: "audio.output.volume")?.reading?.value.number == 62)
        sampler.setCovered(false)
        #expect(hub.activeDemand(for: "battery.power") == .live)
    }

    @Test func aBrightnessEventUpdatesTheBrightnessLeafWithoutPolling() {
        let events = FakeSensorHub.descriptor("display.brightnessEvents", unit: .nits, maxDemand: .event)
        let brightness = FakeSensorHub.descriptor("display.brightness", unit: .percent)
        let hub = FakeSensorHub(catalog: [events, brightness])
        let sampler = TelemetrySampler(hub: { hub })
        sampler.show(visible: ["display.brightness"])
        #expect(hub.activeSubscriptions.contains { $0.ids == ["display.brightnessEvents"] && $0.demand == .event })
        hub.publish("display.brightnessEvents", .vector([300, 55]))
        #expect(sampler.model(for: "display.brightness")?.reading?.value.number == 55)
        // Covered: the watch (which does poll internally) is let go.
        sampler.setCovered(true)
        #expect(!hub.activeSubscriptions.contains { $0.ids.contains("display.brightnessEvents") })
    }

    // MARK: Durations

    @Test func durationsReadAsWordsNotRawSeconds() {
        #expect(TelemetryFormat.duration(45) == "45 s")
        #expect(TelemetryFormat.duration(26 * 60) == "26 min")
        #expect(TelemetryFormat.duration(65 * 60) == "1 h 5 min")
        #expect(TelemetryFormat.duration(2 * 3600) == "2 h")
        #expect(TelemetryFormat.duration(27 * 3600) == "1 d 3 h")
        #expect(TelemetryFormat.duration(-5) == "0 s")
        #expect(TelemetryFormat.value(1560, unit: .seconds) == "26 min")
        #expect(TelemetryFormat.value(50, unit: .percent) == HUDFormat.value(50, unit: .percent))
    }

    // MARK: Review follow-ups

    @Test func theHotkeyHidesOnlyAVisibleKeyWindowOnThisSpace() {
        let hide = TelemetryWindowController.shouldHide
        #expect(hide(true, true, true))
        #expect(!hide(false, true, true), "not key: bring forward")
        #expect(!hide(true, false, true), "another Space: bring here")
        #expect(!hide(true, true, false), "fully covered: raise it")
    }

    @Test func theBrightnessWatchIsNotDoubleSubscribedOrKeptWhileCoveredOnTheRealDisplayPage() {
        let ids = TelemetryLayout.sections(for: .display).flatMap(\.ids)
        #expect(ids.contains("display.brightnessEvents") && ids.contains("display.brightness"))
        let events = FakeSensorHub.descriptor("display.brightnessEvents", unit: .nits, maxDemand: .event)
        let brightness = FakeSensorHub.descriptor("display.brightness", unit: .percent)
        let hub = FakeSensorHub(catalog: [events, brightness])
        let sampler = TelemetrySampler(hub: { hub })
        sampler.show(visible: ids)
        let watchers = hub.activeSubscriptions.filter { $0.ids.contains("display.brightnessEvents") }
        #expect(watchers.count == 1, "no second token when the page already lists the watch")
        hub.publish("display.brightnessEvents", .vector([300, 55]))
        #expect(sampler.model(for: "display.brightness")?.reading?.value.number == 55)
        #expect(sampler.model(for: "display.brightnessEvents")?.reading?.value.vector == [300, 55], "the tile keeps updating")
        sampler.setCovered(true)
        #expect(!hub.activeSubscriptions.contains { $0.ids.contains("display.brightnessEvents") })
        #expect(sampler.demand(for: "display.brightnessEvents") == nil)
    }

    @Test func secondsFormatConsistentlyAndSafely() {
        let d = FakeSensorHub.descriptor("system.uptime", unit: .seconds)
        #expect(TelemetryFormat.range(1800, 5400, descriptor: d) == "30 min – 1 h 30 min")
        #expect(TelemetryFormat.plain(5400, descriptor: d) == "1 h 30 min")
        #expect(TelemetryFormat.spokenUnit(.seconds) == "")
        #expect(TelemetryFormat.value(-90, unit: .seconds, signed: true) == "-2 min")
        #expect(TelemetryFormat.value(90, unit: .seconds, signed: true) == "+2 min")
        #expect(!TelemetryFormat.value(.greatestFiniteMagnitude, unit: .seconds).isEmpty)   // no trap
        let readout = ValueReadout(1560, descriptor: d)
        #expect(readout.value == "26 min" && readout.unit.isEmpty && !readout.spokenPhrase.contains("seconds"))
        let t = Date()
        if let stats = SeriesStats([MetricSample(date: t, value: 1), MetricSample(date: t.addingTimeInterval(60), value: 2)]) {
            let delta = InspectorContent.statistics(stats, now: 2, descriptor: d).last?.value ?? ""
            #expect(delta.hasSuffix("s/min"), "a rate keeps seconds as a unit")
        }
        let reading = MetricReading(id: "system.uptime", value: .number(1560))
        #expect(MetricPresentation.copyText(reading, descriptor: d).contains("1560"))
        #expect(MetricPresentation.preciseText(reading, descriptor: d).contains("1560"))
    }
}
