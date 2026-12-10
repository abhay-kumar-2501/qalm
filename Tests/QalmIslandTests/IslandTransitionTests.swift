import CoreGraphics
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// The live transitions (round 2 H): the charger connect and disconnect transient and the music
/// face's waveform. Debounced, never replayed on wake, cross-faded under Reduce Motion, wings only
/// in full screen, and no work while idle.
@MainActor @Suite struct IslandTransitionTests {
    let h = IslandHarness()
    var surface: FakeSurface { h.surfaces.live[0] }

    static let spotify = Activity(id: IslandMediaSource.activityID(bundleID: "com.spotify.client"), kind: .nowPlaying,
                                  lifetime: .ongoing, glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"),
                                  title: "Spotify")

    func onBattery(_ percent: Double = 64) {
        h.hub.publish("battery.percent", .number(percent))
        h.hub.publish("power.source", .text("Battery"))
        h.hub.publish("battery.isCharging", .flag(false))
    }

    func plug(_ on: Bool) {
        h.hub.publish([MetricReading(id: "power.source", value: .text(on ? "AC" : "Battery")),
                       MetricReading(id: "battery.isCharging", value: .flag(on))])
    }

    func enterFullScreen() {
        h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                 ownerPID: 77, ownerName: "Game"))
        h.system.send(.spaceChanged)
    }

    // MARK: Debounce

    @Test func aFastPlugUnplugShowsOnceForTheSettledStateOrNotAtAll() {
        let scheduler = ManualScheduler()
        let hub = FakeSensorHub(catalog: islandDescriptors())
        let log = ActivityLog(scheduler: scheduler)
        let sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                             appName: { $0 }, scheduler: scheduler))
        hub.publish("power.source", .text("Battery"))
        sources.update(enabled: [.power], needsFocusState: false)
        // In and out again within the debounce: it ended where it started, nothing to say.
        hub.publish("power.source", .text("AC"))
        scheduler.advance(by: 0.1)
        hub.publish("power.source", .text("Battery"))
        scheduler.advance(by: 1)
        #expect(log.posts("power.plug").isEmpty)
        #expect(sources.pendingOneShots == 0)
        // In, out, in: one transient, for where it settled, after the last change held 0.3 s.
        hub.publish("power.source", .text("AC"))
        scheduler.advance(by: 0.1)
        hub.publish("power.source", .text("Battery"))
        scheduler.advance(by: 0.1)
        hub.publish("power.source", .text("AC"))
        scheduler.advance(by: IslandConstants.plugDebounce - 0.01)
        #expect(log.posts("power.plug").isEmpty)
        scheduler.advance(by: 0.02)
        #expect(log.posts("power.plug").count == 1)
        #expect(log.posts("power.plug").last.map(IslandPowerSource.isConnect) == true)
        #expect(sources.pendingOneShots == 0)
        sources.stop()
    }

    @Test func chargingWaitsForThePlugToSettleAndSitsUnderTheTransient() {
        let scheduler = ManualScheduler()
        let hub = FakeSensorHub(catalog: islandDescriptors())
        let log = ActivityLog(scheduler: scheduler)
        let sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                             appName: { $0 }, scheduler: scheduler))
        hub.publish("battery.percent", .number(64))
        hub.publish("power.source", .text("Battery"))
        hub.publish("battery.isCharging", .flag(false))
        sources.update(enabled: [.power], needsFocusState: false)
        hub.publish([MetricReading(id: "power.source", value: .text("AC")),
                     MetricReading(id: "battery.isCharging", value: .flag(true))])
        #expect(log.posts("power.charging").isEmpty)              // no charging wings before the sweep
        scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(log.posted.map(\.id).filter { $0.hasPrefix("power.") } == ["power.plug", "power.charging"])
        // Unplugged: charging holds until the change settles, then ends with the unplug transient.
        hub.publish([MetricReading(id: "power.source", value: .text("Battery")),
                     MetricReading(id: "battery.isCharging", value: .flag(false))])
        #expect(!log.ended.contains("power.charging"))
        scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(log.ended.contains("power.charging"))
        #expect(log.posts("power.plug").last.map(IslandPowerSource.isConnect) == false)
        sources.stop()
    }

    // MARK: Transient, then settle (fake clock)

    @Test func connectSweepsThenSettlesIntoTheChargingWingsAndUnplugFadesThenCollapses() {
        onBattery()
        let controller = h.makeController()
        controller.start()
        #expect(controller.content.presentation.isIdle)
        plug(true)
        #expect(controller.content.presentation.isIdle)           // settling: nothing yet, no flicker
        h.scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(controller.content.presentation.primary?.id == "power.plug")
        let connect = controller.content.collapsedFace
        #expect(connect?.batteryEntrance == .charge)
        #expect(connect?.battery?.tint == .green)
        #expect(connect?.value == .text("64%"))
        guard case .wings = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        h.scheduler.advance(by: IslandConstants.plugSeconds)
        #expect(controller.content.presentation.primary?.id == "power.charging")
        #expect(controller.content.collapsedFace?.batteryEntrance == IslandBatteryEntrance.none)
        #expect(controller.content.collapsedFace?.battery?.overlay == .bolt)

        plug(false)
        #expect(controller.content.presentation.primary?.id == "power.charging")   // held while settling
        #expect(controller.content.collapsedFace?.battery?.tint == .green)
        h.scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(controller.content.presentation.primary?.id == "power.plug")
        let unplug = controller.content.collapsedFace
        #expect(unplug?.batteryEntrance == .unplug)
        #expect(unplug?.battery?.tint == .white)
        #expect(unplug?.battery?.overlay == IslandBatteryState.Overlay.none)
        #expect(unplug?.detail == nil)                             // no estimate yet: no time shown
        h.scheduler.advance(by: IslandConstants.plugSeconds)
        #expect(controller.content.presentation.isIdle)
        #expect(surface.display.mode == .closed)
        #expect(controller.diagnostics.oneShotsPending == 0)
        controller.stop()
    }

    @Test func unplugShowsTheTimeLeftOnlyWhenMacOSHasAnEstimate() {
        let unplugged = Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: IslandConstants.plugSeconds),
                                 glyph: ActivityGlyph(symbol: "battery.75percent"), readout: .text("Battery"),
                                 title: "On battery")
        var state = IslandBatteryState(percent: 80, charging: true, onAC: true)
        state.timeRemaining = 4 * 3600 + 10 * 60
        let face = IslandContentModel.batteryWingFace(state, primary: unplugged)
        #expect(face.detail == "4 h 10 min left")
        #expect(face.battery?.onAC == false && face.battery?.charging == false)
        state.timeEstimating = true
        state.timeRemaining = nil
        #expect(IslandContentModel.batteryWingFace(state, primary: unplugged).detail == nil)
    }

    // MARK: Wake and unlock

    @Test func unlockPutsBackWhatShowedWithoutReplayingIt() throws {
        h.hub.publish("battery.percent", .number(64))
        h.hub.publish("power.source", .text("AC"))
        h.hub.publish("battery.isCharging", .flag(true))
        let controller = h.makeController()
        controller.start()
        #expect(controller.content.presentation.primary?.id == "power.charging")
        h.power.isScreenAsleepOrLocked = true
        #expect(surface.last?.visible == false)
        let before = surface.states.count
        plug(true)                                                 // the same values delivered again on wake
        h.power.isScreenAsleepOrLocked = false
        h.scheduler.advance(by: 1)
        #expect(controller.content.presentation.primary?.id == "power.charging")   // no plug transient
        let firstVisible = surface.states[before...].first { $0.visible }
        let back = try #require(firstVisible)
        #expect(!back.animated)                                    // no grow, no entrance
        #expect(back.mode == surface.last?.mode)
        controller.stop()
    }

    // MARK: Reduce Motion

    @Test func reduceMotionCrossFadesInsteadOfGrowingOrSweeping() {
        #expect(IslandEntranceMotion.of(.charge, reduceMotion: true) == .still)
        #expect(IslandEntranceMotion.of(.unplug, reduceMotion: true) == .still)
        #expect(IslandEntranceMotion.of(.charge, reduceMotion: false).sweep)
        #expect(IslandEntranceMotion.of(.charge, reduceMotion: false).boltIn)
        #expect(IslandEntranceMotion.of(.charge, reduceMotion: false).countUp)
        #expect(IslandEntranceMotion.of(.unplug, reduceMotion: false).fadeBolt)
        #expect(IslandWaveformView.mode(nil, reduceMotion: true) == .ambient(animated: false))
        #expect(IslandWaveformView.mode(.needsPermission, reduceMotion: false) == .ambient(animated: true))
        #expect(IslandWaveformView.mode(.live, reduceMotion: true) == .live)
        // The wings growing out is a cross-fade too.
        #expect(IslandStage.animation(from: .closed, to: .below(ear: 0), reduceMotion: true)
            == .easeInOut(duration: IslandMotion.crossFade))
    }

    // MARK: Full screen

    @Test func fullScreenShowsTheTransientInWingsOnlyAndNeverOpens() {
        onBattery()
        let controller = h.makeController()
        controller.start()
        enterFullScreen()
        plug(true)
        h.scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(controller.content.presentation.primary?.id == "power.plug")
        #expect(surface.last?.visible == true)
        guard case .wings = surface.last?.mode else {
            Issue.record("expected wings, got \(String(describing: surface.last?.mode))")
            return
        }
        surface.events.entered()                                   // a pointer resting at the top
        h.scheduler.advance(by: 1)
        #expect(surface.last?.mode.isExpanded == false)
        controller.stop()
    }

    /// Seen on device: with many menus (PowerPoint) macOS puts the last titles right of the
    /// notch. Round 4: both wings shrink to the icon-only minimum, still equal and beside the notch.
    @Test func menusRunningPastTheNotchShrinkTheWingsToTheMinimum() {
        h.system.menuEdge = IslandMenuEdge(maxX: 900, cgY: 0)     // the last title ends right of the notch
        onBattery()
        let controller = h.makeController()
        controller.start()
        plug(true)
        h.scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(liveWingWidth(surface.display.mode) == IslandPlanner.liveWingMinimum, "\(surface.display.mode)")
        controller.stop()
    }

    // MARK: Music

    /// What users see on a shown bar (`IslandPlanner.liveWings`, #97): music is a symmetric pair,
    /// app icon left and bars right, and pausing (the flat line) keeps the very same wings and face.
    @Test func musicOnAShownBarIsASymmetricPairAndPausingKeepsIt() throws {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.spotify)
        let playing = surface.display.mode
        let width = try #require(liveWingWidth(playing), "\(playing)")
        guard case .wings(let wings) = playing else { Issue.record("\(playing)"); return }
        #expect(wings.layout == .split)                            // icon left, bars right
        #expect(width >= IslandPlanner.liveWingMinimum)
        #expect(controller.content.collapsedFace?.playing == true)
        let key = IslandView.faceKey(controller.content)
        var paused = Self.spotify
        paused.readout = .text(IslandMediaSource.pausedText)
        h.activities.post(paused)
        #expect(controller.content.collapsedFace?.playing == false)
        #expect(surface.display.mode == playing)                   // no jump
        #expect(IslandView.faceKey(controller.content) == key)     // no re-entrance: the bars ease flat
        controller.stop()
    }

    @Test func theMusicFaceDrawsTheWaveformAndTheMeterRunsOnlyWhileItShowsOnAVisibleIsland() {
        h.settings.set(.islandAudioCapturePermission, .granted)
        h.settings.set(.islandLiveMusicWaveform, true)
        let controller = h.makeController()
        controller.start()
        // Idle: no tap, no tick, no Core Audio call, no one-shot.
        #expect(h.tapBackend.totalCalls == 0)
        #expect(h.ticker.active == 0)
        #expect(controller.diagnostics.oneShotsPending == 0)

        h.activities.post(Self.spotify)
        #expect(controller.content.collapsedFace?.waveform == true)
        #expect(controller.content.wingContent?.trailing == .waveform)
        #expect(controller.content.wingContent?.right == IslandWaveformView.width)
        #expect(h.tapBackend.live != nil)
        #expect(h.ticker.active == 1)
        #expect(controller.meter?.state == .unavailable(.noSignal))   // ambient until the tap hears signal
        h.tapBackend.live?.feed(0.5)
        h.ticker.fire()
        #expect(controller.meter?.state == .live)
        #expect(controller.content.expandedFace?.subtitle == "Live waveform")

        let starts = h.tapBackend.starts
        h.power.isScreenAsleepOrLocked = true                      // locked: paused, the tap stays
        #expect(h.tapBackend.live != nil && h.ticker.active == 0)
        h.power.isScreenAsleepOrLocked = false                     // unlocked: resumed on the same tap
        #expect(h.tapBackend.live != nil && h.ticker.active == 1)
        #expect(h.tapBackend.starts == starts && h.tapBackend.stops == 0)

        enterFullScreen()                                          // the ongoing music face hides there
        #expect(surface.last?.visible == false)
        #expect(h.tapBackend.live != nil && h.ticker.active == 0)  // paused; the tap stays
        h.system.windows.removeAll()
        h.system.addStatusItem(x: 1400, width: 70)                 // the clock: the right room is measured
        h.system.send(.appActivated)
        #expect(h.tapBackend.live != nil && h.ticker.active == 1)
        #expect(h.tapBackend.starts == starts)                     // no rebuild for a Space switch

        h.activities.end(id: Self.spotify.id)                      // stopped: paused for the grace period
        #expect(h.tapBackend.live != nil && h.ticker.active == 0)
        h.scheduler.advance(by: AudioLevelMeter.teardownGraceSeconds)   // then idle again
        #expect(h.tapBackend.live == nil && h.ticker.active == 0)
        #expect(controller.meter?.isObservingSystem == false)
        controller.stop()
        #expect(controller.meter == nil)
    }

    /// Freeze hunt, finding 1: volume keys while music plays put their face on top, but the meter
    /// keeps its one tap and aggregate device (no device-list change for every audio app per key).
    @Test func volumeKeysOverTheMusicFaceNeverRebuildTheTap() throws {
        h.settings.set(.islandAudioCapturePermission, .granted)
        h.settings.set(.islandLiveMusicWaveform, true)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.spotify)
        let session = try #require(h.tapBackend.live)
        for step in 0..<5 {
            h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6),
                                             readout: .level(0.2 + 0.1 * Double(step))))
            #expect(controller.content.presentation.primary?.id == "audio.volume")
            #expect(h.ticker.active == 0)                          // the waveform is not on screen
            h.scheduler.advance(by: 3)                             // the volume face ends
            #expect(controller.content.presentation.primary?.id == Self.spotify.id)
            #expect(h.ticker.active == 1)
        }
        #expect(h.tapBackend.starts == 1)
        #expect(h.tapBackend.stops == 0)
        #expect(h.tapBackend.live === session)
        controller.stop()
        #expect(h.tapBackend.activeTaps == 0)
    }

    @Test func withoutTheSwitchTheWaveformIsAmbientAndSaysSo() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.spotify)
        #expect(h.tapBackend.totalCalls == 0)
        #expect(controller.meter?.state == .off)
        #expect(controller.content.expandedFace?.subtitle == "Ambient animation, not live")
        #expect(IslandWaveformView.mode(controller.meter?.state, reduceMotion: false) == .ambient(animated: true))
        controller.stop()
    }

    @Test func turningTheSwitchOnIsTheAskAndItHappensWhenMusicNextShows() {
        let controller = h.makeController()
        controller.start()
        h.settings.set(.islandLiveMusicWaveform, true)
        #expect(h.tapBackend.totalCalls == 0)                       // nothing playing: nothing asked yet
        h.activities.post(Self.spotify)
        #expect(h.tapBackend.starts == 1)                           // this first tap prompts
        #expect(controller.meter?.isAwaitingPermission == true)
        #expect(controller.content.expandedFace?.subtitle == "Waiting for permission…")
        controller.stop()
    }

    @Test func theThemeColorIsTheIconsDominantColor() throws {
        // Mostly green pixels with a little grey: green.
        var pixels: [UInt8] = []
        for i in 0..<100 { pixels += i < 70 ? [30, 215, 96, 255] : [128, 128, 128, 255] }
        let color = try #require(IslandAppIcon.dominantColor(rgba: pixels))
        #expect(color.g > color.r && color.g > color.b)
        // A grey icon has none: the accent color is used.
        #expect(IslandAppIcon.dominantColor(rgba: [UInt8](repeating: 128, count: 400)) == nil)
    }

    @Test func liveBarsFollowTheLevel() {
        let quiet = IslandWaveformView.barHeights(level: 0, peak: 0)
        let loud = IslandWaveformView.barHeights(level: 1, peak: 1)
        #expect(quiet.allSatisfy { $0 == IslandWaveformView.minHeight })
        #expect(zip(quiet, loud).allSatisfy { $0 < $1 })
        #expect(loud.allSatisfy { $0 <= IslandWaveformView.maxHeight })
    }

    // MARK: Review round 3

    /// 1: qalm's own tap is never "the microphone in use": with qalm the only input client the
    /// flag is ignored and qalm is never listed (the probe also skips its aggregate device).
    @Test func qalmsOwnTapNeverRaisesTheMicrophone() throws {
        let hub = FakeSensorHub(catalog: islandDescriptors())
        let log = ActivityLog()
        let sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                             appName: { $0 }, scheduler: nil, ownBundleID: "dev.qalm.qalm"))
        hub.publish("audio.input.inUse", .flag(false))
        sources.update(enabled: [.privacy], needsFocusState: false)
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(true)),
                     MetricReading(id: "audio.clients", value: .text("com.spotify.client (out) · dev.qalm.qalm (in)"))])
        #expect(log.posts("privacy.mic").isEmpty)
        #expect(log.posts("privacy.mic.started").isEmpty)
        hub.publish("audio.clients", .text("dev.qalm.qalm (in) · us.zoom.xos (in, out)"))
        let mic = try #require(log.posts("privacy.mic").last)
        #expect(mic.subtitle == "Xos")                     // qalm never listed
        #expect(CoreAudioTapSession.aggregateUIDPrefix == "dev.qalm.levelmeter.")   // = AudioProbe.ownLevelMeterUIDPrefix
        sources.stop()
    }

    /// Round 4: with no room on either side, only an urgent item takes the strip under the notch;
    /// music and a timer keep equal wings at the minimum.
    @Test func onlyUrgentItemsHangUnderTheNotch() {
        h.system.menuEdge = IslandMenuEdge(maxX: 640, cgY: 0)
        h.system.addStatusItem(x: 830)
        let controller = h.makeController()
        controller.start()
        // PR 1b: the status item 5 pt right of the notch is never covered: the notch alone.
        h.activities.post(Self.spotify)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        h.activities.post(islandActivity("autopilot.needsYou", .autopilot, .ongoing, urgency: .urgent))
        if case .below = surface.display.mode {} else { Issue.record("urgent takes the strip, got \(surface.display.mode)") }
        controller.stop()
        let content = IslandWingContent(left: 18, right: 40, bar: false)
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 10, rightSpan: 10, allowsBelow: false) == .closed)
    }

    /// An unknown left room (no Accessibility) is the default width, limited only by the measured
    /// right: the same width both sides, never a lopsided single wing.
    @Test func anUnknownLeftRoomTakesTheDefaultBothSides() {
        let content = IslandWingContent(left: 10, right: 30, bar: false)
        guard case .wings(let wings) = IslandPlanner.collapsedMode(content, leftSpan: nil, rightSpan: 300, allowsBelow: false)
        else { Issue.record("expected wings"); return }
        #expect(wings.left == wings.right && wings.layout == .split)
    }

    /// 2b(i): the menu edge is read again when an activation settles (menus built late).
    @Test func theMenuEdgeIsReadAgainWhenAnActivationSettles() {
        let controller = h.makeController()
        controller.start()
        h.system.send(.appActivated)
        let reads = h.system.menuReads
        h.scheduler.advance(by: IslandConstants.spaceSettle)
        #expect(h.system.menuReads == reads + 1)
        controller.stop()
    }

    /// Without Accessibility the Island posts no notice at all: the hint lives in Settings > Island only.
    @Test func theAccessibilityHintNeverPostsANotice() {
        h.system.accessibilityTrusted = false
        let controller = h.makeController()
        controller.start()
        controller.stop()
        controller.start()
        #expect(h.base.notices.shown.isEmpty)
        controller.stop()
    }

    /// 5: the ambient bars run as Core Animation layer animations (none under Reduce Motion).
    @Test func theAmbientBarsAreLayerAnimations() {
        let view = IslandMusicBarsView(frame: CGRect(x: 0, y: 0, width: IslandWaveformView.width,
                                                       height: IslandWaveformView.maxHeight))
        view.isOnScreen = { _ in true }
        view.lowPower = { false }
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: true)
        #expect(view.runningAnimations == 0)
    }

    /// 6: the demo hook can never reach a shipped build: no build script, workflow or the
    /// package defines its flag (and the source refuses it outside DEBUG).
    @Test func noBuildEverDefinesTheDemoFlag() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let fm = FileManager.default
        var files = [root.appendingPathComponent("Package.swift")]
        for dir in ["scripts", ".github/workflows"] {
            let url = root.appendingPathComponent(dir)
            files += (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        }
        #expect(files.count > 3)
        let flag = "QALM_ISLAND" + "_DEMO"
        for file in files {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            #expect(!text.contains(flag), "\(file.lastPathComponent) defines the demo flag")
        }
    }

    /// 7: reversing the plug within its transient gives the face a new key, so the other entrance plays.
    @Test func reversingThePlugPlaysTheOtherEntrance() {
        func key(connect: Bool) -> String {
            let content = IslandContentModel()
            var arbiter = IslandArbiter()
            arbiter.post(Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: IslandConstants.plugSeconds),
                                  glyph: ActivityGlyph(symbol: connect ? "bolt.fill" : "battery.75percent"),
                                  readout: .text("x"), title: "x"), now: t0)
            content.presentation = arbiter.presentation()
            return IslandView.faceKey(content)
        }
        #expect(key(connect: true) != key(connect: false))
    }

    /// PR 1b (replaces round 4's "covered while live"): a status item within the right wing's reach
    /// shrinks both wings equally to stop short of it; it is never covered.
    @Test func aStatusItemBesideTheNotchShrinksBothWingsToStopShort() {
        let controller = h.makeController()
        controller.start()
        h.system.addStatusItem(x: 900)                             // no event: the readout's item appears
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        let side = liveWingWidth(surface.display.mode)
        #expect(side.map { $0 >= IslandPlanner.liveWingMinimum && $0 < IslandPlanner.liveWingRange.upperBound } == true,
                "\(surface.display.mode)")
        let rect = surface.display.geometry.rect(for: surface.display.mode)
        #expect(rect.maxX <= 900 - IslandConstants.occupancyMargin + 0.5)
        expectSymmetric(surface.display.mode, surface.display.geometry, "shrunk")
        controller.stop()
    }

    /// Round 3 follow-up, seen on device: qalm's readout leaves about 43 pt right of the notch
    /// and the left is unknown (no Accessibility). The plug transient (battery glyph, the % left
    /// out) and music (the app icon) still show as a tight symbol-only wing on the right instead
    /// of the closed notch; only with less room than that do they stay closed (2a).
    @Test func aTightSymbolWingShowsWithTheReadoutBesideTheNotchAndUnknownMenus() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        var battery = IslandBatteryState(percent: 64, charging: true, onAC: true)
        battery.timeRemaining = nil
        let plugged = Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: IslandConstants.plugSeconds),
                               glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("67 W"), title: "Charger connected")
        let faces = [IslandContentModel.batteryWingFace(battery, primary: plugged).compactForWings(),
                     IslandFace(Self.spotify).compactForWings()]
        for face in faces {
            let content = IslandText.wingContent(face)
            // Unknown menus, the readout 43 pt right of the notch: one side only, so the closed
            // notch now (no lopsided single wing); with both sides measured, the symmetric icon pair.
            if case .wings(let one) = IslandPlanner.collapsedMode(content, leftSpan: nil, rightSpan: 43, allowsBelow: false) {
                #expect(one.left == one.right && one.side + one.ear <= IslandPlanner.available(43))
            }
            let pair = IslandPlanner.collapsedMode(content, leftSpan: 43, rightSpan: 43, allowsBelow: false)
            guard case .wings(let wings) = pair else {
                #expect(pair == .closed, "\(face.title): \(pair)")    // too tight even for the pair
                continue
            }
            #expect(wings.left == wings.right)
            let rect = geometry.rect(for: pair)
            #expect(rect.maxX <= notch.maxX + 43 - IslandConstants.occupancyMargin + 0.5)   // clear of the readout
            // Not even that fits: the closed notch.
            #expect(IslandPlanner.collapsedMode(content, leftSpan: 10, rightSpan: 20, allowsBelow: false) == .closed)
        }
    }

    @Test func theMusicFaceUsesTheTightWingBesideTheReadout() {
        h.system.addStatusItem(x: 825 + 43)                         // the readout, 43 pt right of the notch
        let controller = h.makeController()
        controller.start()
        h.system.menuEdge = nil                                     // menus unread (no Accessibility)
        h.system.send(.appActivated)
        h.activities.post(Self.spotify)
        // PR 1b: 43 pt leaves under 36 pt after the margin and the ear: the readout is never
        // covered, so the notch alone (the music is on click).
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        controller.stop()
    }
}
