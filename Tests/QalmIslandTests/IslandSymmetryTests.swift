import AppKit
import CoreGraphics
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// Symmetric live layouts: the activity's glyph left of the notch, its live element right of it,
/// both wings the same width; with no measured room for that on either side, the safe symbol-only
/// wing or the closed notch, never an uneven pair or both pieces on one side.
@MainActor @Suite struct IslandSymmetryTests {
    static func face(_ id: String, _ kind: ActivityKind, _ symbol: String, _ readout: ActivityReadout,
                     tint: HUDTint = .normal) -> IslandFace {
        IslandFace(Activity(id: id, kind: kind, lifetime: .ongoing, glyph: ActivityGlyph(symbol: symbol, tint: tint),
                            readout: readout, title: id)).compactForWings()
    }

    /// One face per live activity, as the wings show it.
    static var faces: [(String, IslandFace)] {
        var battery = IslandBatteryState(percent: 64, charging: true, onAC: true)
        battery.timeRemaining = nil
        let plug = Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: IslandConstants.plugSeconds),
                            glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("67 W"), title: "Charger connected")
        let charging = Activity(id: "power.charging", kind: .power, lifetime: .ongoing,
                                glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("64%"), title: "Charging")
        return [
            ("mic", face("privacy.mic", .privacy, "mic.fill", .text("Live"), tint: .caution)),
            ("camera", face("privacy.camera", .privacy, "video.fill", .text("Live"))),
            ("call", face("privacy.call", .privacy, "phone.fill", .stopwatch(since: Date().addingTimeInterval(-75)))),
            ("screen recording", face("capture.recording", .capture, "record.circle", .stopwatch(since: Date()))),
            ("charging transient", IslandContentModel.batteryWingFace(battery, primary: plug).compactForWings()),
            ("charging", IslandContentModel.batteryWingFace(battery, primary: charging).compactForWings()),
            ("music", IslandFace(IslandTransitionTests.spotify).compactForWings()),
            ("timer", face("timer.running.tea", .timer, "timer", .countdown(until: Date().addingTimeInterval(252)))),
            ("keep awake", face("control.keepAwake", .keepAwake, "cup.and.saucer", .text("Awake"), tint: .accent)),
            ("tasks", face("autopilot.task", .autopilot, "sparkles", .text("2/3"))),
            ("volume", face("audio.volume", .audio, "speaker.wave.2.fill", .level(0.62))),
            ("brightness", face("display.brightness", .brightness, "sun.max.fill", .level(0.4))),
        ]
    }

    @Test func everyActivityIsBalancedAroundTheNotch() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        for (name, face) in Self.faces {
            let content = IslandText.wingContent(face)
            for spans: (CGFloat, CGFloat) in [(300, 300), (120, 300), (300, 120)] {
                let mode = IslandPlanner.collapsedMode(content, leftSpan: spans.0, rightSpan: spans.1)
                guard case .wings(let wings) = mode else {
                    Issue.record("\(name): expected wings, got \(mode)")
                    continue
                }
                #expect(wings.layout == .split, "\(name): glyph left, live element right")
                #expect(abs(wings.left - wings.right) <= 1, "\(name): \(wings.left) vs \(wings.right)")
                #expect(wings.leftEar == wings.rightEar, "\(name)")
                // Each piece fits its wing at its final width (nothing truncates mid-animation).
                let pad = 2 * wings.padding
                #expect(wings.left - pad >= content.leadingWidth(glyphSize: wings.glyphSize) - 0.5, "\(name)")
                #expect(wings.right - pad >= content.trailingWidth(compact: wings.compact) - 0.5, "\(name)")
                // The shape (and the expanded neck taken from it) is centered on the notch.
                let rect = geometry.rect(for: mode)
                #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) <= 1, "\(name): centered")
            }
        }
    }

    @Test func oneSideWithoutMeasuredRoomDropsTheSymmetricForm() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        for (name, face) in Self.faces {
            let content = IslandText.wingContent(face)
            // One width for both sides: an unknown side takes the default, a measured side limits
            // both; too tight for any wing: the closed notch. Never a lopsided single wing.
            for spans: (CGFloat?, CGFloat?) in [(nil, 300), (14, 300), (300, 14), (nil, 14), (300, nil)] {
                let mode = IslandPlanner.collapsedMode(content, leftSpan: spans.0, rightSpan: spans.1, allowsBelow: false)
                let room = IslandPlanner.symmetricSide(desired: .greatestFiniteMagnitude, leftLimit: IslandPlanner.room(spans.0),
                                                       rightLimit: IslandPlanner.room(spans.1))
                if case .wings(let wings) = mode {
                    #expect(wings.left == wings.right && wings.side + wings.ear <= room, "\(name) \(String(describing: spans))")
                } else {
                    #expect(mode == .closed && room < 40, "\(name) \(String(describing: spans)): \(mode)")
                }
            }
            // Both sides measured, too tight for the value: the icon alone, still symmetric.
            let tight = content.leadingWidth(glyphSize: IslandConstants.wingFontSize) + 2 * IslandConstants.wingPadding
                + IslandConstants.peekTopRadius + IslandConstants.occupancyMargin + 2
            let mode = IslandPlanner.collapsedMode(content, leftSpan: tight, rightSpan: tight, allowsBelow: false)
            guard case .wings(let wings) = mode else {
                Issue.record("\(name): expected the symmetric icon wing, got \(mode)")
                continue
            }
            #expect(wings.layout == .symbol(onLeft: true) || wings.layout == .split, "\(name)")
            #expect(abs(wings.left - wings.right) <= 1, "\(name)")
            #expect(wings.padding >= IslandConstants.minimumTightPadding, "\(name): room before the ear")
            let rect = geometry.rect(for: mode)
            #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) <= 1, "\(name): centered")
        }
    }

    /// The battery's nub never touches the ear: a tight wing keeps at least 3 pt of padding, else closed.
    @Test func aTightBatteryWingKeepsRoomBeforeTheEar() {
        var battery = IslandBatteryState(percent: 64, charging: true, onAC: true)
        battery.timeRemaining = nil
        let content = IslandText.wingContent(.battery(battery, title: "Charging", compact: true))
        let ear = IslandConstants.peekTopRadius + IslandConstants.occupancyMargin
        let atThree = (content.smallLeft + 2 * IslandConstants.minimumTightPadding).rounded(.up) + ear
        if case .wings(let wings) = IslandPlanner.collapsedMode(content, leftSpan: atThree, rightSpan: atThree, allowsBelow: false) {
            #expect(wings.padding >= IslandConstants.minimumTightPadding)
        } else {
            Issue.record("expected a tight symmetric battery wing")
        }
        let atTwo = (content.smallLeft + 4).rounded(.up) + ear
        #expect(IslandPlanner.collapsedMode(content, leftSpan: atTwo, rightSpan: atTwo, allowsBelow: false) == .closed)
    }

    /// Mic, camera and call faces carry their activity, so the left wing draws the app's icon.
    @Test func privacyFacesDrawTheirAppOnTheLeft() {
        for (name, face) in Self.faces where ["mic", "camera", "call"].contains(name) {
            #expect(face.privacyActivityID?.hasPrefix("privacy.") == true, "\(name)")
        }
        #expect(Self.faces.first { $0.0 == "music" }?.1.privacyActivityID == nil)
    }

    // MARK: Shared motion

    /// The content waits for the shape (90% open, from the spring itself) and the panel shrinks
    /// only once a close has settled, so nothing is clipped while growing or snaps after closing.
    @Test func contentDelayAndSettleComeFromTheSpring() {
        #expect(abs(IslandMotion.progress(at: IslandMotion.contentDelay) - 0.9) < 0.001)
        #expect(IslandMotion.contentDelay > 0.2 && IslandMotion.contentDelay < IslandMotion.response)
        #expect(IslandChargeSequence.revealStart == IslandMotion.contentDelay)
        #expect(IslandConstants.shrinkSettle == IslandMotion.settleSeconds)
        #expect(IslandMotion.progress(at: IslandMotion.settleSeconds - IslandMotion.contentFadeOut / 2) >= 0.999)
        #expect(IslandConstants.shrinkSettle > IslandMotion.response * 1.4)
        // Critically damped: progress only rises and never passes 1.
        var last = 0.0
        for step in 1...100 {
            let p = IslandMotion.progress(at: Double(step) * 0.01)
            #expect(p >= last && p <= 1)
            last = p
        }
    }

    @Test func oneSpringForEveryTransitionWithNoOvershoot() {
        #expect(IslandMotion.dampingFraction >= 1)
        #expect(abs(IslandMotion.response - 0.45) < 0.001)
        let modes: [IslandMode] = [.closed, .wings(wing: 40, strip: 0), .expanded(height: 150), .below(ear: 7)]
        for old in modes {
            for new in modes where new != old {
                let animation = IslandStage.animation(from: old, to: new, reduceMotion: false)
                #expect(animation == IslandMotion.spring || animation == IslandMotion.spring.delay(IslandMotion.contentFadeOut / 2),
                        "\(old) → \(new)")
                #expect(IslandStage.animation(from: old, to: new, reduceMotion: true)
                        == .easeInOut(duration: IslandMotion.crossFade))
            }
        }
        // Content swaps: a slight scale in; Reduce Motion is a plain cross-fade.
        #expect(IslandMotion.swap(reduceMotion: false).scale == 0.96)
        #expect(IslandMotion.swap(reduceMotion: true) == IslandMotion.Swap(scale: 1, delay: 0, duration: IslandMotion.crossFade))
        #expect(IslandMotion.value(reduceMotion: true) == nil)
        #expect(IslandMotion.value(reduceMotion: false) == IslandMotion.spring)
    }

    // MARK: Charging

    @Test func theConnectSequenceCountsUpHoldsAndSettles() {
        let s = IslandChargeSequence(connect: true, percent: 64, reduceMotion: false)
        #expect(s.total == IslandConstants.plugSeconds)
        #expect(s.phase(at: 0) == .widen)
        #expect(s.shownPercent(at: 0) == 44)
        #expect(s.boltOpacity(at: 0) == 0)
        #expect(s.boltScale(at: 0) == IslandChargeSequence.boltFromScale)
        #expect(!s.revealDone(at: IslandChargeSequence.revealStart))
        #expect(s.revealDone(at: IslandChargeSequence.revealStart + IslandChargeSequence.revealSeconds))
        #expect(s.phase(at: IslandChargeSequence.revealStart + 0.1) == .reveal)
        // The count only rises, and lands exactly on the charge.
        var last = s.shownPercent(at: 0)
        for step in 1...40 {
            let value = s.shownPercent(at: Double(step) * 0.05)
            #expect(value >= last)
            last = value
        }
        #expect(s.shownPercent(at: IslandChargeSequence.revealStart + IslandChargeSequence.countUpSeconds) == 64)
        #expect(s.boltOpacity(at: 1.2) > 0.99)
        #expect(s.boltScale(at: 1.2) > 0.99)
        #expect(s.phase(at: 1.5) == .hold)
        #expect(s.phase(at: s.settleStart) == .settle)
        #expect(s.phase(at: s.total) == .done)
        #expect(s.shownPercent(at: s.total) == 64)
    }

    @Test func theUnplugSequenceIsShorterAndQuieter() {
        let s = IslandChargeSequence(connect: false, percent: 64, reduceMotion: false)
        #expect(s.total < IslandChargeSequence(connect: true, percent: 64, reduceMotion: false).total)
        #expect(s.shownPercent(at: 0) == 64)                       // no count
        #expect(s.boltOpacity(at: 0) == 1)
        #expect(s.boltOpacity(at: IslandChargeSequence.revealStart + IslandChargeSequence.unplugFadeSeconds) == 0)
        #expect(s.phase(at: s.total) == .done)
        #expect(IslandEntranceMotion.of(.unplug, reduceMotion: false).fadeBolt)
        #expect(!IslandEntranceMotion.of(.unplug, reduceMotion: false).sweep)
    }

    @Test func reduceMotionShowsTheFinalChargeAtOnce() {
        let s = IslandChargeSequence(connect: true, percent: 64, reduceMotion: true)
        #expect(s.countFrom == 64)
        #expect(s.shownPercent(at: 0) == 64)
        #expect(s.boltOpacity(at: 0) == 1)
        #expect(s.phase(at: 0.1) == .hold)
        #expect(IslandEntranceMotion.of(.charge, reduceMotion: true) == .still)
    }

    // MARK: Ambient bars

    @Test func theAmbientBarsRestWhenHiddenOrInLowPowerAndUseACappedFrameRate() {
        let view = IslandMusicBarsView(frame: CGRect(x: 0, y: 0, width: IslandWaveformView.width,
                                                       height: IslandWaveformView.maxHeight))
        var visible = false
        var lowPower = false
        view.isOnScreen = { _ in visible }
        view.lowPower = { lowPower }
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        #expect(view.runningAnimations == 0)                       // not on screen: at rest
        visible = true
        view.refresh()
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)
        #expect(view.animationFrameRates.allSatisfy { $0.preferred == IslandMusicBarsView.ambientFrameRate.preferred && $0.maximum == IslandMusicBarsView.ambientFrameRate.maximum })
        #expect(IslandMusicBarsView.ambientFrameRate.maximum <= 30)
        lowPower = true
        view.refresh()
        #expect(view.runningAnimations == 0)                       // Low Power Mode: at rest
        lowPower = false
        view.refresh()
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)
        view.configure(color: .systemGreen, mode: .resting, reduceMotion: false)   // paused
        #expect(view.runningAnimations == 0)
        // A detached view (the face gone) never animates.
        let detached = IslandMusicBarsView(frame: .zero)
        detached.lowPower = { false }
        detached.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        #expect(detached.runningAnimations == 0)
    }

    // MARK: Level faces

    /// Rapid volume key repeats update the same face in place: one entrance (the shape is not
    /// re-presented and the face keeps its id), the value and level move.
    @Test func rapidLevelRepeatsUpdateInPlace() throws {
        let h = IslandHarness()
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)      // room measured on both sides
        h.system.addStatusItem(x: 1001)
        let controller = h.makeController()
        controller.start()
        func volume(_ level: Double) {
            h.activities.post(Activity(id: "audio.volume", kind: .audio,
                                       lifetime: .transient(seconds: IslandConstants.volumeSeconds),
                                       glyph: ActivityGlyph(symbol: "speaker.wave.2.fill"), readout: .level(level),
                                       title: "Volume"))
        }
        volume(0.30)
        let surface = h.surfaces.live[0]
        let mode = surface.display.mode
        guard case .wings(let wings) = mode else {
            Issue.record("expected wings, got \(mode)")
            return
        }
        #expect(abs(wings.left - wings.right) <= 1)
        for step in 1...8 {
            volume(0.30 + Double(step) * 0.05)
            h.scheduler.advance(by: 0.05)
        }
        #expect(surface.display.mode == mode)                     // no resize, no re-entrance
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        let level = try #require(controller.content.collapsedFace?.level)
        #expect(abs(level - 0.70) < 0.001)
        controller.stop()
    }
}
