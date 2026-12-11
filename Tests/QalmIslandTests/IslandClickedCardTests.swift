import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The clicked (pinned) card is the one Island state that may take the keyboard: it shows a ✕,
/// and Esc, ⌘W and the ✕ close it and give up the keyboard, nothing more (no app is activated).
/// The hover card, the bar and the wings never take the keyboard and never activate anything. Headless:
/// fake surfaces, and real panels that are never ordered in.
@MainActor @Suite struct IslandClickedCardTests {
    static let keepAwake = IslandSymmetryPropertyTests.kinds[4]
    let h = IslandHarness()
    var surface: FakeSurface { h.surfaces.live[0] }

    private func started() -> IslandController {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        return controller
    }

    private var closable: Bool { surface.last?.closable == true }
    private var expanded: Bool { surface.last?.mode.isExpanded == true }

    // MARK: Which state may take the keyboard

    @Test func onlyTheClickedCardIsClosable() {
        let controller = started()
        #expect(!closable)                                          // the wings
        surface.events.clicked()
        #expect(surface.last?.mode.isBezel == true && !closable)    // the clicked bar
        surface.events.openDetails()
        #expect(expanded && closable)                               // the clicked card
        surface.events.clicked()                                    // a second click closes it
        #expect(!expanded && !closable)
        controller.stop()
    }

    @Test func theHoverBarIsNeverClosable() {
        let controller = started()
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(surface.last?.mode.isBezel == true)
        #expect(surface.states.allSatisfy { !$0.closable })
        controller.stop()
    }

    /// Unread menus: hover opens the card itself (unpinned). It is not closable until clicked.
    @Test func theHoverCardIsNotClosableUntilClicked() {
        h.system.menuEdge = nil
        let controller = started()
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(expanded, "got \(String(describing: surface.last?.mode))")
        #expect(surface.states.allSatisfy { !$0.closable })
        surface.events.clicked()                                    // pins it
        #expect(expanded && closable)
        controller.stop()
    }

    @Test func theSurfaceTakesTheKeyboardOnlyForTheClickedCard() {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let card = IslandMode.expanded(height: 160, side: nil, neck: nil)
        func state(_ mode: IslandMode, closable: Bool, visible: Bool = true) -> IslandSurfaceState {
            IslandSurfaceState(visible: visible, mode: mode, shown: true, hideWhileSharing: false, geometry: geometry,
                               closable: closable)
        }
        #expect(IslandWindowSurface.isKeyable(state(card, closable: true)))
        #expect(!IslandWindowSurface.isKeyable(state(card, closable: false)))                  // the hover card
        #expect(!IslandWindowSurface.isKeyable(state(card, closable: true, visible: false)))   // hidden
        #expect(!IslandWindowSurface.isKeyable(state(.closed, closable: true)))
        #expect(IslandWindowSurface.closePlacement(state(card, closable: true)) != nil)        // the ✕
        #expect(IslandWindowSurface.closePlacement(state(card, closable: false)) == nil)
        #expect(IslandWindowSurface.closePlacement(state(.closed, closable: false)) == nil)
    }

    @Test func thePanelBecomesKeyOnlyWhenAllowed() {
        let panel = IslandPanel()
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        panel.allowsKey = true
        #expect(panel.canBecomeKey && !panel.canBecomeMain)
        #expect(!panel.isVisible)                                   // never ordered in
    }

    // MARK: Esc, ⌘W and the ✕

    @Test(arguments: ["escape", "close"])
    func escAndCommandWAndTheCrossCloseTheCard(_ how: String) {
        let controller = started()
        surface.openCard()
        #expect(expanded && closable)
        if how == "escape" { surface.events.escape() } else { surface.events.close() }
        #expect(!expanded && !closable)
        #expect(surface.last?.mode.isBezel == false)
        controller.stop()
    }

    private static func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags, code: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)!
    }

    @Test func commandWOnTheKeyPanelCloses() {
        let panel = IslandPanel()
        var closes = 0
        panel.onClose = { closes += 1 }
        let commandW = Self.key("w", .command, code: 13)
        #expect(IslandPanel.isCloseShortcut(commandW))
        #expect(!IslandPanel.isCloseShortcut(Self.key("w", [.command, .option], code: 13)))
        #expect(!IslandPanel.isCloseShortcut(Self.key("q", .command, code: 12)))
        #expect(!IslandPanel.isCloseShortcut(Self.key("w", [], code: 13)))
        #expect(!panel.performKeyEquivalent(with: commandW))        // not the clicked card: not ours
        #expect(closes == 0)
        panel.allowsKey = true
        #expect(panel.performKeyEquivalent(with: commandW))
        #expect(closes == 1)
        panel.performClose(nil)                                     // File > Close, if a menu sends it
        #expect(closes == 2)
    }

    @Test func escOnThePanelOrItsViewCloses() {
        let panel = IslandPanel()
        let root = IslandRootView()
        var escapes = 0
        panel.onEscape = { escapes += 1 }
        root.onEscape = { escapes += 1 }
        panel.cancelOperation(nil)
        root.cancelOperation(nil)
        #expect(escapes == 2)
    }

    @Test func theCrossShowsOnlyOnTheClickedCardAndCloses() throws {
        let root = IslandRootView(frame: CGRect(x: 0, y: 0, width: 420, height: 160))
        root.shapeSize = CGSize(width: 420, height: 160)
        var closes = 0
        root.onClose = { closes += 1 }
        #expect(root.closeButton.isHidden || root.closeButton.superview == nil)   // no ✕ by default
        #expect(!root.acceptsFirstResponder)
        let frame = CGRect(x: 26, y: 7, width: IslandCardClose.size, height: IslandCardClose.size)
        root.closeFrame = frame
        #expect(root.closeButton.superview === root && !root.closeButton.isHidden)
        #expect(root.subviews.last === root.closeButton)                          // above the content
        #expect(root.acceptsFirstResponder)
        #expect(root.closeButton.accessibilityLabel() == "Close")
        // Placed at its frame in the shape (top-left origin) in the view's bottom-left coordinates.
        #expect(root.closeButton.frame == CGRect(x: 26, y: 160 - 7 - IslandCardClose.size,
                                                 width: IslandCardClose.size, height: IslandCardClose.size))
        let point = CGPoint(x: root.closeButton.frame.midX, y: root.closeButton.frame.midY)
        #expect(root.hitTest(point) === root.closeButton)
        root.closeButton.performClick(nil)
        #expect(closes == 1)
        root.closeFrame = nil
        #expect(root.closeButton.isHidden)
        #expect(!root.acceptsFirstResponder)
    }

    // MARK: Where the ✕ goes

    /// On a notched display the ✕ sits in the band beside the notch, on the leading side, inside
    /// the card, clear of the notch, and the card keeps its size.
    @Test func theCrossSitsInTheBandBesideTheNotch() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        let mode = IslandMode.expanded(height: 160, side: nil, neck: nil)
        let placement = try #require(IslandCardClose.placement(geometry: geometry, mode: mode))
        #expect(placement.contentOffset == 0)
        let shape = geometry.rect(for: mode)
        let frame = placement.frame
        #expect(frame.minX == geometry.expandedEar + IslandConstants.expandedPadding)   // the content's leading edge
        #expect(frame.maxX + IslandCardClose.gap <= notch.minX - shape.minX)          // clear of the notch
        #expect(frame.minY >= 0 && frame.maxY <= geometry.neckHeight)                 // in the band
        #expect(abs(frame.midY - geometry.neckHeight / 2) <= 0.5)
        #expect(CGRect(origin: .zero, size: shape.size).contains(frame))
    }

    /// Beside a near status item the band part is a neck: the ✕ stays inside the neck when it fits,
    /// and otherwise takes a row of its own at the top of the body.
    @Test func theCrossKeepsInsideANeckOrTakesARow() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        let wide = IslandMode.expanded(height: 160, side: nil, neck: 60)
        let inNeck = try #require(IslandCardClose.placement(geometry: geometry, mode: wide))
        let notchStart = notch.minX - geometry.rect(for: wide).minX
        #expect(inNeck.contentOffset == 0)
        #expect(inNeck.frame.minX >= notchStart - 60 + IslandCardClose.gap)
        #expect(inNeck.frame.maxX + IslandCardClose.gap <= notchStart)
        let narrow = IslandMode.expanded(height: 160, side: nil, neck: 12)
        let row = try #require(IslandCardClose.placement(geometry: geometry, mode: narrow))
        #expect(row.contentOffset == IslandConstants.expandedTopPadding + IslandCardClose.size)
        #expect(row.frame.minY >= geometry.neckHeight)                                // below the band
    }

    /// The pill has no band: the ✕ takes a row at the top, and the clicked card grows by it.
    @Test func onThePillTheClickedCardGrowsByTheCrossRow() throws {
        h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true)]
        h.system.primaryScreenHeight = 1080
        let controller = started()
        surface.events.clicked()                                    // no notch: a click opens the card
        guard case .expanded(let pinned, _, _) = surface.last?.mode else {
            Issue.record("expected the card, got \(String(describing: surface.last?.mode))")
            return
        }
        #expect(closable)
        let mode = try #require(surface.last?.mode)
        let placement = try #require(IslandCardClose.placement(geometry: surface.display.geometry, mode: mode))
        #expect(placement.contentOffset > 0)
        surface.events.escape()
        #expect(!expanded)
        let layout = controller.content.expandedLayout(topInset: surface.display.geometry.expandedTopInset,
                                                       shapeWidth: surface.display.geometry.expandedShapeWidth(side: nil),
                                                       ear: surface.display.geometry.expandedEar)
        #expect(pinned == layout.height + placement.contentOffset)
        controller.stop()
    }

    // MARK: Focus: closing activates nothing

    /// The Island has no seam that activates an app: closing the card only gives up the keyboard.
    @Test func theControllerHasNoAppActivationSeam() {
        let labels = Mirror(reflecting: h.islandDependencies).children.compactMap(\.label).map { $0.lowercased() }
        #expect(!labels.contains { $0.contains("focus") || $0.contains("activat") }, "\(labels)")
    }

    /// The person clicks one of qalm's own windows (Settings) while the card is pinned: the card
    /// closes as for any other app, and nothing switches them back.
    @Test func clickingAQalmWindowWhileThePinnedCardShowsIsNotReversed() {
        let controller = started()
        surface.openCard()
        #expect(closable)
        let own = ProcessInfo.processInfo.processIdentifier
        h.system.frontmostPID = own
        h.system.send(.appActivated)
        #expect(!expanded && !closable)
        #expect(h.system.frontmostPID == own)                        // still where they went
        #expect(h.system.watchedPIDs.last == own)                    // the Island follows their switch
        h.scheduler.advance(by: 30)
        #expect(h.system.frontmostPID == own)
        controller.stop()
    }

    /// Clicking elsewhere (another app comes forward) and moving away close it as before.
    @Test func clickingElsewhereOrMovingAwayStillCloses() {
        let controller = started()
        surface.openCard()
        h.system.send(.appActivated)
        #expect(!expanded && !closable)
        surface.openCard()
        #expect(closable)
        surface.events.entered()
        surface.events.exited()
        h.scheduler.advance(by: IslandConstants.pinTimeout)
        #expect(!expanded && !closable)
        controller.stop()
        #expect(controller.diagnostics == .off)
    }

    // MARK: One render per click

    /// A click that pins the open hover card lays it out once; a click that opens the bar from
    /// closed lays it out once too (the pointer's own change).
    @Test func aClickLaysTheIslandOutOnce() {
        h.system.menuEdge = nil                                     // hover opens the card itself
        let controller = started()
        let closedCount = surface.states.count
        surface.events.clicked()                                    // closed → open
        #expect(surface.states.count == closedCount + 1)
        #expect(expanded && closable)
        surface.events.clicked()                                    // closes it again
        surface.events.exited()
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(expanded && !closable)                              // the hover card
        let hoverCount = surface.states.count
        surface.events.clicked()                                    // pinned in place
        #expect(surface.states.count == hoverCount + 1)
        #expect(expanded && closable)
        controller.stop()
    }

    @Test func aFirstClickOnTheWingsLaysOutOnce() {
        let controller = started()
        let count = surface.states.count
        surface.events.clicked()                                    // the bar
        #expect(surface.last?.mode.isBezel == true)
        #expect(surface.states.count == count + 1)
        controller.stop()
    }

    // MARK: The keyboard hand-back

    @MainActor final class FakeKeyTaker: IslandKeyTaking {
        var allowsKey = false
        private(set) var log: [String] = []
        func takeKey() { log.append("take") }
        func giveUpKey() { log.append("giveUp") }
    }

    @Test func theKeyboardGoesBackOnlyOnceTheMorphHasSettled() {
        let panel = FakeKeyTaker()
        let handoff = IslandKeyHandoff(panel: panel)
        handoff.applied(keyable: true, morphs: true)                // the clicked card opens
        #expect(panel.allowsKey && panel.log == ["take"])
        handoff.applied(keyable: false, morphs: true)               // it closes: the morph starts
        #expect(!panel.allowsKey)                                   // stops taking keys at once
        #expect(panel.log == ["take"])                              // but nothing is reordered yet
        handoff.settled()
        #expect(panel.log == ["take", "giveUp"])
    }

    @Test func aStaleSettleForACardPinnedAgainKeepsTheKeyboard() {
        let panel = FakeKeyTaker()
        let handoff = IslandKeyHandoff(panel: panel)
        handoff.applied(keyable: true, morphs: true)
        handoff.applied(keyable: false, morphs: true)               // closing...
        handoff.applied(keyable: true, morphs: true)                // ...and pinned again before it settled
        handoff.settled()                                           // the closing morph's late callback
        #expect(!panel.log.contains("giveUp"))
        #expect(panel.allowsKey)
    }

    @Test func withNoMorphTheKeyboardGoesBackAtOnce() {
        let panel = FakeKeyTaker()
        let handoff = IslandKeyHandoff(panel: panel)
        handoff.applied(keyable: true, morphs: false)
        handoff.applied(keyable: false, morphs: false)              // hidden, or a jump
        #expect(panel.log == ["take", "giveUp"])
        #expect(!panel.allowsKey)
    }
}
