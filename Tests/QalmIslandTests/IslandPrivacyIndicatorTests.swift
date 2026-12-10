import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The Island never draws over macOS privacy indicators or system status items, in any state
/// (design spec 6, PR 1b): the window-list classifier, indicator fixtures (beside the notch,
/// mid-bar, far right), the mic-start timeline (no frame with an overlap), the card's neck, and
/// apps' items under the 3-second event bar only.
@MainActor @Suite struct IslandPrivacyIndicatorTests {
    let notch = CGRect(x: 646, y: 924, width: 179, height: 32)   // the default built-in display

    static let keepAwake = Activity(id: IslandContentModel.keepAwakeID, kind: .keepAwake, lifetime: .ongoing,
                                    glyph: ActivityGlyph(symbol: "cup.and.saucer"), readout: .text("Awake"),
                                    title: "Keep awake is on")
    static let mic = Activity(id: "privacy.mic", kind: .privacy, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "mic.fill"),
                              readout: .text("Live"), title: "Microphone", subtitle: "Voice Memos")

    func window(_ name: String?, owner: String = "Control Center", bundle: String? = "com.apple.controlcenter") -> IslandWindowInfo {
        IslandWindowInfo(number: 1, layer: 25, bounds: CGRect(x: 900, y: 0, width: 30, height: 24), ownerPID: 400,
                         ownerName: owner, name: name, ownerBundleID: bundle)
    }

    // MARK: Classifier

    @Test func theClassifierTellsIndicatorsSystemItemsAndAppsApart() {
        #expect(StatusItemClassifier.kind(of: window("AudioVideoModule")) == .privacyIndicator)
        #expect(StatusItemClassifier.kind(of: window("ScreenRecording")) == .privacyIndicator)
        #expect(StatusItemClassifier.kind(of: window("Location")) == .privacyIndicator)
        #expect(StatusItemClassifier.kind(of: window(nil, owner: "screencaptureui", bundle: "com.apple.screencaptureui"))
            == .privacyIndicator)
        for name in ["BentoBox-0", "Clock", "WiFi", "Battery", "Sound", "FocusModes", "NowPlaying", "Siri"] {
            #expect(StatusItemClassifier.kind(of: window(name)) == .system, "\(name)")
        }
        // Without Screen Recording macOS gives no names: a Control Center window could be anything.
        #expect(StatusItemClassifier.kind(of: window(nil)) == .system)
        #expect(StatusItemClassifier.kind(of: window(nil, bundle: nil)) == .system)   // by owner name
        #expect(StatusItemClassifier.kind(of: window("Item-0")) == .thirdParty)
        #expect(StatusItemClassifier.kind(of: window("Item-12")) == .thirdParty)
        // Only a surely-app item may go under the event bar: a named one could be a new module.
        #expect(StatusItemClassifier.kind(of: window("Amphetamine")) == .system)
        #expect(StatusItemClassifier.kind(of: window("Wi-Fi")) == .system)
        #expect(StatusItemClassifier.kind(of: window("Now Playing")) == .system)
        #expect(StatusItemClassifier.kind(of: window("Audio Video Module")) == .privacyIndicator)
        #expect(StatusItemClassifier.kind(of: window(nil, owner: "", bundle: nil)) == .thirdParty)
        var unknown = window(nil, bundle: nil)
        unknown.ownerName = nil
        #expect(StatusItemClassifier.kind(of: unknown) == .system)
        #expect(StatusItemClassifier.kind(of: window(nil, owner: "Bartender", bundle: "com.surteesstudios.Bartender"))
            == .thirdParty)
    }

    // MARK: Spans

    func spans(_ items: [IslandWindowInfo], coverThirdParty: Bool = false, privacy: Bool = false) -> (left: CGFloat?, right: CGFloat?) {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        return MenuBarOccupancy.neverCoverSpans(notch: geometry.notch!, band: geometry.band,
                                                items: MenuBarOccupancy.statusItems(items, primaryHeight: 956),
                                                coverThirdParty: coverThirdParty, privacyActive: privacy)
    }

    @Test func anIndicatorKeepsAFewPointsAndOtherItemsTheUsualMargin() {
        let indicator = spans([privacyIndicator(x: 825 + 60)])
        #expect(IslandPlanner.room(indicator.right) == 60 - IslandConstants.indicatorClearance)
        let item = spans([appItem(x: 825 + 60)])
        #expect(IslandPlanner.room(item.right) == 60 - IslandConstants.occupancyMargin)
        // The event bar may run over an app's item, never over the indicator.
        #expect(spans([appItem(x: 825 + 60)], coverThirdParty: true).right == nil)
        #expect(spans([privacyIndicator(x: 825 + 60)], coverThirdParty: true).right == indicator.right)
    }

    @Test func whileTheMicIsOnRoomIsKeptForAnIndicatorNotYetListed() {
        let items = [appItem(x: 1000)]
        let quiet = IslandPlanner.room(spans(items).right)!
        let live = IslandPlanner.room(spans(items, privacy: true).right)!
        #expect(quiet - live >= IslandConstants.indicatorReserve - 8)
        // Once the indicator is in the list, it decides and no reserve is added.
        let listed = spans(items + [privacyIndicator(x: 960)], privacy: true)
        #expect(IslandPlanner.room(listed.right) == 960 - 825 - IslandConstants.indicatorClearance)
    }

    // MARK: Fixtures through the controller

    /// Runs `body` with the controller showing a live activity and the given status windows.
    func live(_ items: [IslandWindowInfo], activity: Activity = Self.keepAwake,
              _ body: (IslandHarness, FakeSurface) -> Void) {
        let h = IslandHarness()
        h.system.windows += items
        let controller = h.makeController()
        controller.start()
        h.activities.post(activity)
        body(h, h.surfaces.live[0])
        controller.stop()
    }

    func expectClear(_ h: IslandHarness, _ surface: FakeSurface, _ label: String,
                     sourceLocation: SourceLocation = #_sourceLocation) {
        expectNeverCovers(surface.display.mode, surface.display.geometry, windows: h.system.windows, primaryHeight: 956,
                          eventBar: false, label, sourceLocation: sourceLocation)
        expectSymmetric(surface.display.mode, surface.display.geometry, label, sourceLocation: sourceLocation)
    }

    @Test func anIndicatorRightBesideTheNotchLeavesTheNotchAndTheCardKeepsToANeck() {
        live([privacyIndicator(x: 827)]) { h, surface in
            #expect(surface.display.mode == .closed)           // under 36 pt: notch only
            expectClear(h, surface, "compact")
            surface.events.clicked()                           // content on click: the card, necked
            guard case .expanded(_, _, let neck) = surface.display.mode else {
                Issue.record("expected the card, got \(surface.display.mode)")
                return
            }
            #expect(neck == 0)
            expectClear(h, surface, "card")
            #expect(surface.display.geometry.shape(for: surface.display.mode).neck != nil)
        }
    }

    @Test func aMidBarIndicatorShrinksBothWingsEquallyToStopShort() throws {
        live([privacyIndicator(x: 825 + 70)]) { h, surface in
            guard case .wings(let wings) = surface.display.mode else {
                Issue.record("expected wings, got \(surface.display.mode)")
                return
            }
            let rect = surface.display.geometry.rect(for: surface.display.mode)
            let gap = (825 + 70) - rect.maxX
            #expect(gap >= IslandConstants.indicatorClearance && gap < IslandConstants.indicatorClearance + 1)
            #expect(wings.side >= IslandPlanner.liveWingMinimum)
            expectClear(h, surface, "compact")
            surface.events.clicked()                           // the bar, capped the same way
            expectClear(h, surface, "clicked")
            surface.events.openDetails()                       // the card, necked in the band
            expectClear(h, surface, "card")
        }
    }

    @Test func aFarRightIndicatorChangesNothing() {
        var wide: IslandMode?
        live([]) { _, surface in wide = surface.display.mode }
        live([privacyIndicator(x: 1300)]) { h, surface in
            #expect(surface.display.mode == wide)
            expectClear(h, surface, "compact")
            surface.events.clicked()
            expectClear(h, surface, "bar")
            surface.events.openDetails()
            expectClear(h, surface, "card")
        }
    }

    @Test func theEventBarMayRunOverAnAppsItemButNotTheSystems() {
        for (item, mayCover) in [(appItem(x: 900), true), (privacyIndicator(x: 900), false)] {
            let h = IslandHarness(autoBezel: true)
            h.system.windows.append(item)
            let controller = h.makeController()
            controller.start()
            h.activities.post(IslandSymmetryPropertyTests.kinds[0])   // the charger: an event, the bar plays
            let surface = h.surfaces.live[0]
            if mayCover {
                #expect(surface.display.mode.isBezel)
                expectNeverCovers(surface.display.mode, surface.display.geometry, windows: h.system.windows,
                                  primaryHeight: 956, eventBar: true, "event bar")
            } else {
                expectClear(h, surface, "event bar beside an indicator")
            }
            // Settled back into the wings, the app's item is kept clear again.
            h.scheduler.advance(by: IslandConstants.bezelSeconds + 0.1)
            expectClear(h, surface, "after the event")
            controller.stop()
        }
    }

    // MARK: Mic start

    /// The mic starts while music shows wide wings: the indicator appears in the same turn as the
    /// mic's activity. Every frame the controller applies from then on keeps clear of it, whether
    /// the window list already has it (named or not) or not yet (the reserve), and once it is
    /// listed it decides.
    @Test func micStartGivesWayInTheSameFrameWithNoOverlap() {
        for listedAtOnce in [true, false] {
            for named in [true, false] {
                let h = IslandHarness()
                h.system.windows.append(appItem(x: 1000))
                let controller = h.makeController()
                controller.start()
                h.activities.post(IslandNeverCoverTests.music)
                let surface = h.surfaces.live[0]
                let before = surface.states.count
                // macOS places the indicator before the other items (or beside Control Center,
                // pushing the app's item left: both are checked).
                let indicator = privacyIndicator(x: 1000 - 40, named: named)
                if listedAtOnce { h.system.windows.append(indicator) }
                h.activities.post(Self.mic)
                for state in surface.states[before...] {
                    expectNeverCovers(state.mode, state.geometry, windows: h.system.windows + [indicator], primaryHeight: 956,
                                      eventBar: false, "listed \(listedAtOnce) named \(named)")
                }
                if !listedAtOnce { h.system.windows.append(indicator) }
                let reads = h.system.windowReads
                h.scheduler.advance(by: IslandConstants.indicatorSettleReads.last! + 0.01)
                #expect(h.system.windowReads >= reads + IslandConstants.indicatorSettleReads.count)
                for state in surface.states[before...] {
                    expectNeverCovers(state.mode, state.geometry, windows: h.system.windows, primaryHeight: 956,
                                      eventBar: false, "settled listed \(listedAtOnce) named \(named)")
                }
                expectClear(h, surface, "settled")
                controller.stop()
            }
        }
    }

    @Test func anIndicatorPushingTheItemsLeftIsStillNeverCovered() {
        let h = IslandHarness()
        h.system.windows.append(appItem(x: 1000))
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        let surface = h.surfaces.live[0]
        let before = surface.states.count
        h.activities.post(Self.mic)   // not listed yet: the reserve holds
        let shifted = [appItem(x: 1000 - 40), privacyIndicator(x: 1000 - 4, named: false)]
        for state in surface.states[before...] {
            expectNeverCovers(state.mode, state.geometry, windows: shifted, primaryHeight: 956, eventBar: false, "reserve")
        }
        h.system.windows.removeAll { $0.number == 701 }
        h.system.windows += shifted
        h.scheduler.advance(by: 1)
        expectClear(h, surface, "settled")
        controller.stop()
    }

    /// The only reads left are the off-main fallback for indicators that come without an event
    /// (screen recording, location), backing off from `liveRecheckInterval` while quiet (C1). An event reads at
    /// once and pushes the fallback back a whole wait.
    @Test func theIndicatorGoingAwayGivesTheRoomBackAndOnlyTheRecheckReads() {
        let h = IslandHarness()
        h.system.windows += [appItem(x: 1000), privacyIndicator(x: 900)]
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.mic)
        h.activities.post(Self.keepAwake)
        h.scheduler.advance(by: 1)
        let narrow = h.surfaces.live[0].display.geometry.rect(for: h.surfaces.live[0].display.mode)
        h.system.windows.removeAll { $0.number == 700 }
        h.activities.end(id: Self.mic.id)
        h.scheduler.advance(by: 1)
        let wide = h.surfaces.live[0].display.geometry.rect(for: h.surfaces.live[0].display.mode)
        #expect(wide.width > narrow.width)
        let reads = h.system.windowReads
        h.scheduler.advance(by: 30)
        // Backing off while nothing changes: 2, 4, 8, then 15 s apart (at 2, 6, 14 and 29 s).
        #expect(h.system.windowReads == reads + 4)
        let quiet = h.system.windowReads
        h.system.send(.appsChanged)                                  // an event: read at once
        #expect(h.system.windowReads == quiet + 1)
        let wait = IslandController.liveRecheckBackoff.last!         // not a reset: the wait stays
        h.scheduler.advance(by: wait - 0.1)
        #expect(h.system.windowReads == quiet + 1)                   // no fallback read right after it
        h.scheduler.advance(by: 0.1)
        #expect(h.system.windowReads == quiet + 2)
        controller.stop()
    }

    // MARK: Real time

    /// A status item that appears between events is read before the shape next changes (every
    /// geometry change re-reads the window list), not only at launch or on an activity post.
    @Test func everyShapeChangeReadsTheStatusItemsFirst() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        let surface = h.surfaces.live[0]
        h.activities.post(Self.keepAwake)
        h.scheduler.advance(by: 1)
        // An indicator arrives with no event qalm sees (another app's location use, say); then the
        // shape changes (a click opens the bar): it must see the new indicator first.
        h.system.windows.append(privacyIndicator(x: 825 + 120, named: true))
        let reads = h.system.windowReads
        surface.events.clicked()
        #expect(h.system.windowReads > reads)
        expectClear(h, surface, "click")
        surface.events.openDetails()
        expectClear(h, surface, "card")
        controller.stop()
    }

    // MARK: The live levels readout (PR 1b, #105) under the same limits

    /// A volume key on an external output (glyph and device name left, rounded value and its bar
    /// right) with an indicator or app item at every distance from the notch: the wings stay
    /// symmetric and clear, and what the view draws always fits the wing (the planner falls back
    /// to the compact value, then the glyph alone, then the notch; it never widens a wing).
    @Test func theLevelsReadoutObeysTheNeverCoverLimitsAtEveryDistance() throws {
        let notchMaxX: CGFloat = 825
        var wingsAtLargeOffsets = 0
        for offset in stride(from: CGFloat(2), through: 200, by: 6) {
            for (item, clearance) in [(privacyIndicator(x: notchMaxX + offset), IslandConstants.indicatorClearance),
                                      (appItem(x: notchMaxX + offset), IslandConstants.occupancyMargin)] {
                let h = IslandHarness()
                h.system.windows.append(item)
                let controller = h.makeController()
                controller.start()
                defer { controller.stop() }
                h.hub.publish([MetricReading(id: "audio.output.device", value: .text("AirPods Pro")),
                               MetricReading(id: "audio.output.transport", value: .text("Bluetooth"))])
                h.hub.publish("audio.output.volume", .number(50))
                h.hub.publish("audio.output.volume", .number(56.25))
                let label = "\(item.name ?? "item") at +\(offset)"
                #expect(controller.content.presentation.primary?.id == "audio.volume", "\(label)")
                let surface = h.surfaces.live[0]
                expectClear(h, surface, label)
                // The room each wing has before the item, less its clearance and the ear: under the
                // live minimum the Island stays the notch, otherwise both wings keep at least it.
                let room = (offset - clearance - IslandConstants.peekTopRadius).rounded(.down)
                guard case .wings(let wings) = surface.display.mode else {
                    #expect(surface.display.mode == .closed, "\(label): expected the notch, got \(surface.display.mode)")
                    #expect(room < IslandPlanner.liveWingMinimum, "\(label): \(room) pt of room but no wings")
                    continue
                }
                #expect(room >= IslandPlanner.liveWingMinimum, "\(label): wings with only \(room) pt of room")
                #expect(wings.side >= IslandPlanner.liveWingMinimum, "\(label)")
                let rect = surface.display.geometry.rect(for: surface.display.mode)
                let gap = item.bounds.minX - rect.maxX
                #expect(gap >= clearance, "\(label): \(gap) pt to the item, \(clearance) required")
                if offset >= 150 { wingsAtLargeOffsets += 1 }
                let content = try #require(controller.content.wingContent)
                let leading = content.leadingWidth(glyphSize: wings.glyphSize) + 2 * min(wings.padding, IslandConstants.minimumTightPadding)
                #expect(leading <= wings.side + 0.5, "\(label): leading piece \(leading) in a \(wings.side) wing")
                if wings.layout == .split {
                    let trailing = content.trailingWidth(compact: wings.compact) + 2 * IslandConstants.wingPadding
                    #expect(trailing <= wings.side + 0.5, "\(label): value \(trailing) in a \(wings.side) wing")
                }
            }
        }
        // Offsets 152...200, both item kinds: the width checks above ran on real wings.
        #expect(wingsAtLargeOffsets >= 2 * 9, "only \(wingsAtLargeOffsets) wing cases at large offsets")
    }
}
