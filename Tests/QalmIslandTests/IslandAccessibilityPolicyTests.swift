import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The Accessibility policy: the safe rule (unread menus count as reaching the notch) whenever
/// access is missing; one first-time prompt, only when wings would show if the menus were
/// readable; grants and revokes followed live. Fakes only: no prompt, no Accessibility call.
@MainActor @Suite struct IslandAccessibilityPolicyTests {
    let h = IslandHarness()
    var surface: FakeSurface { h.surfaces.live[0] }

    static let music = Activity(id: IslandMediaSource.activityID(bundleID: "com.spotify.client"), kind: .nowPlaying,
                                lifetime: .ongoing, glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"),
                                title: "Spotify")

    /// Room on the right and left (menus end far left) once Accessibility is granted.
    func denied() -> IslandController {
        h.system.accessibilityTrusted = false
        h.system.addStatusItem(x: 825 + 120)
        let controller = h.makeController()
        controller.start()
        return controller
    }

    func grant() {
        h.system.accessibilityTrusted = true
        h.system.send(.accessibilityChanged)
    }

    @Test func deniedKeepsTheSafeRuleAndNeverAsksAtLaunch() {
        let controller = denied()
        #expect(surface.display.mode == .closed)
        #expect(h.prompt.presented == 0, "never at launch, even with an idle face")
        #expect(h.system.accessibilityRequests == 0, "never opens the system flow by itself")
        controller.stop()
    }

    @Test func theFirstTimeWingsWouldShowItAsksOnceAndNotNowIsRemembered() {
        let controller = denied()
        h.activities.post(Self.music)
        #expect(surface.display.mode == .closed, "safe rule: nothing beside the notch")
        #expect(h.prompt.presented == 1)
        #expect(!h.settings.get(.islandAccessibilityAsked), "remembered once answered, not when shown")
        h.prompt.pressNotNow()
        #expect(h.settings.get(.islandAccessibilityAsked))
        h.activities.post(islandActivity("keepAwake.active", .keepAwake, .ongoing, readout: .text("1:00")))
        h.system.send(.appActivated)
        h.system.send(.spaceChanged)
        #expect(h.prompt.presented == 1, "no re-prompt")
        #expect(h.system.accessibilityRequests == 0, "Not now never opens the system flow")
        #expect(surface.display.mode == .closed)
        controller.stop()
    }

    @Test func notNowStaysRememberedAcrossARestart() {
        let first = denied()
        h.activities.post(Self.music)
        h.prompt.pressNotNow()
        first.stop()
        let second = h.makeController()
        second.start()
        h.activities.post(Self.music)
        h.system.send(.appActivated)
        #expect(h.prompt.presented == 1)
        second.stop()
    }

    @Test func allowOpensTheSystemFlowOnceAndNothingElse() {
        let controller = denied()
        h.activities.post(Self.music)
        h.prompt.pressAllow()
        #expect(h.system.accessibilityRequests == 1)
        #expect(surface.display.mode == .closed, "still the safe rule until macOS grants it")
        h.system.send(.appActivated)
        #expect(h.prompt.presented == 1 && h.system.accessibilityRequests == 1)
        controller.stop()
    }

    @Test func noPromptWhenWingsWouldNotShowAnyway() {
        h.system.accessibilityTrusted = false
        h.system.windows = [IslandWindowInfo(number: 99, layer: 25, bounds: CGRect(x: 830, y: 0, width: 600, height: 33),
                                             ownerPID: 400, ownerName: "Control Center")]   // no room on the right
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(h.prompt.presented == 0)
        #expect(!h.settings.get(.islandAccessibilityAsked))
        controller.stop()
    }

    @Test func noPromptWhileGrantedOrAfterAGrant() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(h.prompt.presented == 0)
        controller.stop()
    }

    @Test func aGrantMidSessionBringsTheWingsWithoutARelaunch() {
        let controller = denied()
        h.activities.post(Self.music)
        #expect(surface.display.mode == .closed)
        grant()
        #expect(!surface.display.mode.isClosed, "wings: \(surface.display.mode)")
        #expect(h.system.menuReads >= 1)
        #expect(!h.prompt.isUp, "a grant takes the prompt down")
        controller.stop()
    }

    @Test func aGrantIsAlsoSeenOnTheNextAppActivation() {
        let controller = denied()
        h.activities.post(Self.music)
        h.system.accessibilityTrusted = true      // no notification arrived
        h.system.send(.appActivated)
        #expect(!surface.display.mode.isClosed)
        controller.stop()
    }

    @Test func aRevokeMidSessionGoesBackToTheSafeRuleSilently() {
        h.system.addStatusItem(x: 825 + 120)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(!surface.display.mode.isClosed)
        h.system.accessibilityTrusted = false
        h.system.send(.accessibilityChanged)
        #expect(surface.display.mode == .closed)
        #expect(h.prompt.presented == 0, "a revoke is silent")
        controller.stop()
    }

    @Test func aRevokeAfterAGrantNeverAsksAgainOnceAsked() {
        let controller = denied()
        h.activities.post(Self.music)
        h.prompt.pressNotNow()
        grant()
        h.system.accessibilityTrusted = false
        h.system.send(.accessibilityChanged)
        #expect(surface.display.mode == .closed)
        #expect(h.prompt.presented == 1)
        controller.stop()
    }

    @Test func nothingAsksWhileLockedAndStopTakesThePromptDown() {
        let controller = denied()
        h.power.isScreenAsleepOrLocked = true
        h.activities.post(Self.music)
        #expect(h.prompt.presented == 0)
        h.power.isScreenAsleepOrLocked = false
        h.system.send(.appActivated)
        #expect(h.prompt.presented == 1)
        controller.stop()
        #expect(h.prompt.isUp == false)
    }
}
