import AppKit
import CoreGraphics
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// The bezel-expanded bar's geometry: both sides equal along the top edge, square top corners on
/// the top of the screen, at most 8 pt taller than the notch, opaque black, no shadow, and only
/// the shape takes the mouse.
@MainActor @Suite struct IslandBezelGeometryTests {
    let geometry = IslandGeometry(screen: defaultBuiltIn)

    private func plan(menuSpan: CGFloat? = nil, statusSpan: CGFloat? = nil, screen: IslandScreen = defaultBuiltIn) -> IslandBezel {
        let geometry = IslandGeometry(screen: screen)
        return IslandPlanner.bezel(notch: geometry.notch!, frame: geometry.frame, leftSpan: menuSpan, rightSpan: statusSpan)
    }

    @Test(arguments: [defaultBuiltIn, moreSpace, largerText])
    func theBarHangsFromTheTopEdgeSymmetricAndLow(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        let mode = IslandMode.bezel(plan(screen: screen))
        let rect = geometry.rect(for: mode)
        #expect(rect.maxY == screen.frame.maxY)                                  // AppKit maxY: the top of the screen
        #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) <= 1)   // equal sides
        #expect(rect.height >= notch.height && rect.height <= notch.height + 8)
        #expect(rect.contains(notch))
        let shape = geometry.shape(for: mode)
        #expect(shape.topRadius == 0 && shape.rightTopRadius == 0)              // square top corners
        // The cutout's own radius plus how far the bar runs below it.
        #expect(shape.bottomRadius == geometry.notchRadius + rect.height - notch.height)
        #expect(geometry.panelFrame(for: mode) == rect)                         // no shadow room
    }

    @Test func theReachIsTheMaximumOrTheMeasuredLimitNeverUnderTheFloor() {
        #expect(plan().side == IslandConstants.bezelMaximumSide)                  // nothing beside the notch: 200
        #expect(plan(menuSpan: 400).side == IslandConstants.bezelMaximumSide)     // plenty of room: 200
        #expect(plan(menuSpan: 120).side == 120 - IslandConstants.occupancyMargin)  // the menus limit it
        #expect(plan(menuSpan: 400, statusSpan: 100).side == 100 - IslandConstants.occupancyMargin)   // the status items
        #expect(plan(menuSpan: 0).side == IslandPlanner.liveWingMinimum)          // never under the 36 pt floor
        #expect(plan(statusSpan: 10).side == IslandPlanner.liveWingMinimum)
    }

    /// A repeated `mouseEntered` while the pointer is already inside (AppKit sends one after the
    /// tracking areas swap under a resting pointer) starts nothing: no second entry, no move.
    @Test func aRepeatedEnterWhileInsideStartsNothing() throws {
        let rect = geometry.rect(for: .bezel(plan()))
        let root = IslandRootView(frame: CGRect(origin: .zero, size: rect.size))
        root.shapeSize = rect.size
        var enters = 0, moves = 0
        root.onEnter = { enters += 1 }
        root.onMove = { _ in moves += 1 }
        let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: CGPoint(x: 5, y: 5), modifierFlags: [],
                                                        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                        trackingNumber: 0, userData: nil))
        root.mouseEntered(with: event)
        #expect(enters == 1)
        root.mouseEntered(with: event)
        root.mouseEntered(with: event)
        #expect(enters == 1 && moves == 0)
    }

    /// Wired to the pointer: a repeated enter while settled neither restarts the dwell nor resets
    /// the movement anchor, so the next real move (3 pt from the anchor) restarts it exactly once.
    @Test func aRepeatedEnterKeepsTheDwellAndTheAnchor() {
        let rect = geometry.rect(for: .bezel(plan()))
        let root = IslandRootView(frame: CGRect(origin: .zero, size: rect.size))
        root.shapeSize = rect.size
        let scheduler = ManualScheduler()
        let pointer = IslandPointer(scheduler: scheduler, expandOn: .hover)
        root.onEnter = { pointer.entered() }
        root.onMove = { pointer.moved(to: $0) }
        let event = NSEvent.enterExitEvent(with: .mouseEntered, location: CGPoint(x: 5, y: 5), modifierFlags: [],
                                           timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                           trackingNumber: 0, userData: nil)!
        root.mouseEntered(with: event)
        pointer.moved(to: CGPoint(x: 100, y: 100))                  // anchors
        scheduler.advance(by: IslandConstants.hoverDwell * 0.6)
        root.mouseEntered(with: event)                              // redundant: ignored
        pointer.moved(to: CGPoint(x: 103, y: 100))                  // 3 pt from the anchor: a real move
        scheduler.advance(by: IslandConstants.hoverDwell * 0.6)
        #expect(!pointer.isOpen)                                    // dwell restarted by the move, not by the enter
        scheduler.advance(by: IslandConstants.hoverDwell * 0.5)
        #expect(pointer.isBezel)
    }

    @Test func onlyTheBlackShapeTakesTheMouse() {
        let mode = IslandMode.bezel(plan())
        let rect = geometry.rect(for: mode)
        #expect(geometry.acceptsMouse(CGPoint(x: rect.minX + 1, y: rect.maxY - 1), mode: mode))
        #expect(geometry.acceptsMouse(CGPoint(x: rect.maxX - 1, y: rect.midY), mode: mode))
        #expect(!geometry.acceptsMouse(CGPoint(x: rect.minX - 1, y: rect.maxY - 1), mode: mode))   // the menu bar beside it
        #expect(!geometry.acceptsMouse(CGPoint(x: rect.maxX + 1, y: rect.midY), mode: mode))
        #expect(!geometry.acceptsMouse(CGPoint(x: rect.midX, y: rect.minY - 1), mode: mode))       // under it
        let root = IslandRootView(frame: CGRect(origin: .zero, size: rect.size))
        root.shapeSize = rect.size
        #expect(root.hitTest(CGPoint(x: 2, y: rect.height - 2)) != nil)
        let wider = IslandRootView(frame: CGRect(origin: .zero, size: CGSize(width: rect.width + 40, height: rect.height + 20)))
        wider.shapeSize = rect.size                                                  // a panel still at a larger frame
        #expect(wider.hitTest(CGPoint(x: 5, y: 5)) == nil)                          // outside the shape: passes through
    }

    /// Rendered: opaque black right up to each edge (square top corners, black inside near the
    /// left, right and bottom edges), rounded bottom corners, nothing drawn outside.
    @Test func theBarIsOpaqueBlackToItsEdges() throws {
        let mode = IslandMode.bezel(plan())
        let spec = geometry.shape(for: mode)
        let display = IslandDisplayModel(content: IslandContentModel(), screen: defaultBuiltIn)
        display.mode = mode
        let stage = IslandStage(mode: mode, shape: spec, shown: true)
        let size = CGSize(width: spec.size.width, height: spec.size.height + 10)
        let view = IslandView(display: display, stage: stage).frame(width: size.width, height: size.height, alignment: .top)
        let pixel = try Self.pixels(of: view, size: size)
        let w = Int(spec.size.width), h = Int(spec.size.height)
        for (x, y) in [(0, 0), (w - 1, 0)] {                                   // square top corners
            #expect(pixel(x, y) == [0, 0, 0, 255], "corner \(x),\(y)")
        }
        for (x, y) in [(2, h / 2), (w - 3, h / 2), (w / 2, h - 2), (2, 1), (w - 3, 1)] {   // black near each edge
            #expect(pixel(x, y) == [0, 0, 0, 255], "edge \(x),\(y)")
        }
        #expect(pixel(0, h - 1)[3] == 0 && pixel(w - 1, h - 1)[3] == 0)        // rounded bottom corners
        for y in h + 1..<Int(size.height) {                                     // no shadow under it
            for x in stride(from: 0, to: w, by: 3) { #expect(pixel(x, y)[3] == 0) }
        }
    }

    /// Renders `view` at 1x; RGBA (premultiplied) at (x, y), y from the top.
    static func pixels(of view: some View, size: CGSize) throws -> (Int, Int) -> [UInt8] {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        #expect(width == Int(size.width) && height == Int(size.height))
        let pixels = data
        return { x, y in
            guard x >= 0, y >= 0, x < width, y < height else { return [0, 0, 0, 0] }
            let i = (y * width + x) * 4
            return Array(pixels[i..<i + 4])
        }
    }
}

/// What the bar says, per kind of activity.
@MainActor @Suite struct IslandBezelLineTests {
    @Test func chargingAndUnplugged() {
        var state = IslandBatteryState()
        state.percent = 64
        state.charging = true
        state.onAC = true
        state.timeRemaining = 4800
        state.adapterWatts = 96
        let charging = IslandBezelLine.make(face: .battery(state, title: "Charging", entrance: .charge), activity: nil)
        #expect(charging.style == .charging && charging.bolt && charging.countUp)
        #expect(charging.leftText == "64%")
        #expect(charging.rightText?.hasSuffix("to full · 96 W") == true)
        state.charging = false
        state.onAC = false
        state.timeRemaining = 7200
        let unplugged = IslandBezelLine.make(face: .battery(state, title: "On battery"), activity: nil)
        #expect(unplugged.style == .battery && unplugged.leftText == "64%")
        #expect(unplugged.rightText?.hasSuffix("left") == true)
    }

    @Test func musicCallTimerKeepAwakeNoticeAndOthers() {
        let music = Activity(id: "media.nowPlaying.com.apple.Music", kind: .nowPlaying, lifetime: .ongoing,
                             glyph: ActivityGlyph(symbol: "music.note"), readout: .text("Playing"), title: "Music")
        let line = IslandBezelLine.make(face: IslandFace(music), activity: music)
        #expect(line.style == .music && line.bars && line.leftText == "Music" && line.rightText == "Playing")

        let since = Date(timeIntervalSinceReferenceDate: 100)
        let call = Activity(id: "privacy.call", kind: .privacy, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "video.fill"),
                            readout: .stopwatch(since: since), title: "FaceTime", subtitle: "On a call")
        let callLine = IslandBezelLine.make(face: IslandFace(call), activity: call, appName: "FaceTime")
        #expect(callLine.style == .call && callLine.leftText == "FaceTime" && callLine.rightValue == .stopwatch(since: since))

        let until = Date(timeIntervalSinceReferenceDate: 5000)
        let timer = Activity(id: "timer.running.a", kind: .timer, lifetime: .ongoing,
                             glyph: ActivityGlyph(symbol: "timer", progress: 0.4), readout: .countdown(until: until), title: "Tea")
        let timerLine = IslandBezelLine.make(face: IslandFace(timer), activity: timer)
        #expect(timerLine.style == .timer && timerLine.leftText == "Tea" && timerLine.rightValue == .countdown(until: until))

        let awake = Activity(id: IslandContentModel.keepAwakeID, kind: .keepAwake, lifetime: .ongoing,
                             glyph: ActivityGlyph(symbol: "cup.and.saucer"), readout: .countdown(until: until), title: "Keep awake is on")
        let awakeLine = IslandBezelLine.make(face: IslandFace(awake), activity: awake, time: { _ in "17:00" })
        #expect(awakeLine.style == .keepAwake && awakeLine.leftText == nil && awakeLine.rightText == "until 17:00")

        let notice = Activity(id: "notice.update", kind: .notice, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "bell"),
                              title: "Update ready", subtitle: "Restart to finish")
        let noticeLine = IslandBezelLine.make(face: IslandFace(notice), activity: notice)
        #expect(noticeLine.style == .notice && noticeLine.leftText == "Update ready")

        let other = islandActivity("bluetooth.connected", .bluetooth, .transient(seconds: 4), readout: .text("80%"))
        let otherLine = IslandBezelLine.make(face: IslandFace(other), activity: other)
        #expect(otherLine.style == .other && otherLine.leftText == "bluetooth.connected" && otherLine.rightValue == .text("80%"))
    }
}

/// The timeline on a fake clock: an event shows its details along the bezel for about 3 s, then
/// settles back into the wings; a new event extends it; rapid events are one expansion; a click
/// toggles the bar and it stays; Esc, a click in another app and a Space change close it; the
/// card only from the chevron; full screen, an auto-hidden bar, no notch and Focus unchanged.
@MainActor @Suite struct IslandBezelTimelineTests {
    let h: IslandHarness
    var surface: FakeSurface { h.surfaces.live[0] }
    var mode: IslandMode? { surface.last?.mode }
    var bezel: Bool { mode?.isBezel == true }

    init() {
        h = IslandHarness(catalog: islandDescriptors(including: [FakeSensorHub.descriptor("system.focus")]), autoBezel: true)
        h.settings.set(.islandExpandOn, .click)
    }

    private func started() -> IslandController {
        let controller = h.makeController()
        controller.start()
        return controller
    }

    private let plug = Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 10),
                                glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("96 W"), title: "Charger connected")
    private let timerDone = islandActivity("timer.finished.a", .timer, .transient(seconds: 20), urgency: .urgent,
                                           readout: .text("Done"))

    /// How many times the surface went into the bar.
    private var entries: Int {
        var count = 0
        var was = false
        for state in surface.states {
            if state.mode.isBezel, !was { count += 1 }
            was = state.mode.isBezel
        }
        return count
    }

    private var everExpanded: Bool { surface.states.contains { $0.mode.isExpanded } }

    @Test func anEventShowsAlongTheBezelThenSettles() {
        let controller = started()
        h.activities.post(plug)
        #expect(bezel)
        h.scheduler.advance(by: 2.9)
        #expect(bezel)
        h.scheduler.advance(by: 0.2)
        #expect(!bezel)
        if case .wings = mode {} else { Issue.record("settled into \(String(describing: mode)), not the wings") }
        #expect(!everExpanded)
        controller.stop()
    }

    @Test func aNewEventExtendsAndRapidEventsAreOneExpansion() {
        let controller = started()
        h.activities.post(plug)
        h.scheduler.advance(by: 2)
        h.activities.post(timerDone)                    // a new event while out: extends, in place
        h.scheduler.advance(by: 2)
        #expect(bezel)                                  // 4 s after the first event
        h.scheduler.advance(by: 1.1)
        #expect(!bezel)
        #expect(entries == 1)
        controller.stop()
    }

    @Test func aRepostThatSaysTheSameIsNotAnEvent() {
        let controller = started()
        let music = Activity(id: "media.nowPlaying.com.apple.Music", kind: .nowPlaying, lifetime: .ongoing,
                             glyph: ActivityGlyph(symbol: "music.note"), readout: .text("Playing"), title: "Music")
        h.activities.post(music)
        #expect(bezel)
        h.scheduler.advance(by: 3.1)
        #expect(!bezel)
        h.activities.post(music)                        // the same again (an update): stays settled
        #expect(!bezel)
        var paused = music
        paused.readout = .text(IslandMediaSource.pausedText)
        h.activities.post(paused)
        #expect(!bezel)                                  // a pause is not an event
        h.activities.post(music)                         // resuming within the media grace is not either
        #expect(!bezel)
        controller.stop()
    }

    @Test func trackChangesShowButTheSameKindAtMostOnceIn30Seconds() {
        let controller = started()
        var music = Activity(id: "media.nowPlaying.com.apple.Music", kind: .nowPlaying, lifetime: .ongoing,
                             glyph: ActivityGlyph(symbol: "music.note"), readout: .text("Playing"), title: "Song A")
        h.activities.post(music)
        #expect(bezel)
        h.scheduler.advance(by: 10)
        music.title = "Song B"                           // a track change inside 30 s: the wings only
        h.activities.post(music)
        #expect(!bezel)
        h.scheduler.advance(by: 21)
        music.title = "Song C"                           // after 30 s: shown
        h.activities.post(music)
        #expect(bezel)
        controller.stop()
    }

    @Test func micAndCameraFlapsDoNotRetrigger() {
        let controller = started()
        let mic = islandActivity("privacy.mic.started", .privacy, .transient(seconds: 3), readout: .text("Live"))
        h.activities.post(mic)
        #expect(bezel)
        h.scheduler.advance(by: 4)
        #expect(!bezel)
        h.activities.post(mic)                           // the mic flaps back on within 30 s
        #expect(!bezel)
        controller.stop()
    }

    @Test func aRunOfEventsLastsAtMostSixSeconds() {
        let controller = started()
        h.activities.post(plug)
        h.scheduler.advance(by: 2.5)
        h.activities.post(timerDone)                     // extends to 5.5 s
        h.scheduler.advance(by: 2.5)
        h.activities.post(Activity(id: "notice.saved", kind: .notice, lifetime: .transient(seconds: 20),
                                   glyph: ActivityGlyph(symbol: "bell"), title: "Saved", subtitle: "Done"))
        h.scheduler.advance(by: 0.9)                     // 5.9 s: still out
        #expect(bezel)
        h.scheduler.advance(by: 0.2)                     // 6.1 s: the cap, whatever else arrived
        #expect(!bezel)
        #expect(entries == 1)
        controller.stop()
    }

    @Test func aClickOnTheAutoBarEndsItInsteadOfPinningIt() {
        let controller = started()
        h.activities.post(plug)
        #expect(bezel && controller.isAutoBezelActive)
        surface.events.clicked()
        #expect(!bezel)
        #expect(!controller.isAutoBezelActive)
        surface.events.clicked()                         // a click now opens (and pins) the bar
        #expect(bezel)
        controller.stop()
    }

    /// An item that appeared with no event just before the click must not turn the click that
    /// ends the event's bar into one that opens the card.
    @Test func aClickOnTheAutoBarStillEndsItWhenAnItemAppearedJustBefore() throws {
        let controller = started()
        h.activities.post(plug)
        #expect(bezel && controller.isAutoBezelActive)
        let notch = try #require(surface.display.geometry.notch)
        h.system.addStatusItem(x: notch.maxX + 30)       // no event: only the click's read would see it
        surface.events.clicked()
        #expect(!bezel && !controller.isAutoBezelActive)
        #expect(mode?.isExpanded != true)
        controller.stop()
    }

    @Test func aCrowdedMenuBarKeepsTheWingsForEventsButAClickShowsTheBar() {
        h.system.menuEdge = IslandMenuTitles(maxX: 560, cgY: 0)   // menus end 86 pt before the notch: side 74
        let controller = started()
        h.activities.post(plug)
        #expect(!bezel)
        if case .wings = mode {} else { Issue.record("expected the wings, got \(String(describing: mode))") }
        surface.events.clicked()
        #expect(bezel)
        controller.stop()
    }

    @Test func aSpaceChangeAndFocusEndTheAutoBar() {
        let controller = started()
        h.activities.post(plug)
        h.system.send(.spaceChanged)
        #expect(!bezel && !controller.isAutoBezelActive)
        h.activities.post(timerDone)
        #expect(bezel)
        h.hub.publish("system.focus", .text("Work"))
        #expect(!bezel && !controller.isAutoBezelActive)
        controller.stop()
    }

    /// Menus at the notch: no bar fits, a click opens the card, never narrower than the default,
    /// and inside the menu bar it keeps to the notch (a neck), so it covers no menu title.
    @Test func theCardIsNeverNarrowerThanTheDefaultEvenWithCrowdedMenus() throws {
        h.system.menuEdge = IslandMenuTitles(maxX: 640, cgY: 0)
        let controller = started()
        surface.openCard()
        let geometry = surface.display.geometry
        let notch = try #require(geometry.notch)
        let open = try #require(mode)
        #expect(open.isExpanded, "\(open)")
        let card = geometry.rect(for: open)
        #expect(card.width == geometry.expandedShapeWidth)       // the old 419 pt card
        #expect(abs((notch.minX - card.minX) - (card.maxX - notch.maxX)) <= 0.5)
        #expect(card.maxY == geometry.frame.maxY)
        let title = MenuBarOccupancy.appKitRect(fromCG: try #require(h.system.menuEdge?.frames.first),
                                                primaryHeight: h.system.primaryScreenHeight)
        for part in geometry.visibleRects(for: open) {
            let overlap = part.intersection(title)
            #expect(overlap.isNull || overlap.width <= 0 || overlap.height <= 0, "\(part) covers the menu title \(title)")
        }
        controller.stop()
    }

    @Test func theBarReadsAsOneSummaryForVoiceOver() {
        var state = IslandBatteryState()
        state.percent = 64
        state.onAC = false
        state.timeRemaining = 7200
        let face = IslandFace.battery(state, title: "On battery")
        let line = IslandBezelLine.make(face: face, activity: nil)
        #expect(line.summary(face: face).hasPrefix("On battery, 64%, "))
    }

    @Test func aClickTogglesTheBarWhichClosesThreeSecondsAfterThePointerLeft() {
        let controller = started()
        surface.events.clicked()
        #expect(bezel)
        surface.events.clicked()
        #expect(!bezel)
        surface.events.entered()
        surface.events.clicked()
        surface.events.exited()
        h.scheduler.advance(by: 2.9)
        #expect(bezel)
        h.scheduler.advance(by: 0.2)                     // `pinTimeout` after leaving, as the card (#80)
        #expect(!bezel)
        #expect(!everExpanded)
        controller.stop()
    }

    @Test func escAClickElsewhereAndASpaceChangeClose() {
        let controller = started()
        surface.events.clicked()
        surface.events.escape()
        #expect(!bezel)
        surface.events.clicked()
        h.system.send(.appActivated)                    // a click in another app
        #expect(!bezel)
        surface.events.clicked()
        h.system.send(.spaceChanged)
        #expect(!bezel)
        controller.stop()
    }

    @Test func theCardOpensOnlyFromTheChevron() {
        let controller = started()
        h.activities.post(plug)
        h.activities.post(timerDone)
        h.scheduler.advance(by: 5)
        #expect(!everExpanded)                           // never the drop-down on its own
        surface.events.clicked()
        #expect(bezel && !everExpanded)
        surface.events.openDetails()
        #expect(mode?.isExpanded == true)
        surface.events.clicked()
        #expect(mode?.isExpanded == false && !bezel)
        controller.stop()
    }

    @Test func hoverEntersTheBarNeverTheCardWhenTheSettingIsOn() {
        h.settings.set(.islandExpandOn, .hover)
        let controller = started()
        surface.events.entered()
        h.scheduler.advance(by: 0.3)
        #expect(bezel && !everExpanded)
        surface.events.exited()
        h.scheduler.advance(by: 0.4)
        #expect(!bezel)
        controller.stop()
    }

    /// The pointer came in while an event's bar showed and the dwell opened it under the bar:
    /// still unpinned, so a click closes it (back to the wings) instead of pinning it, and hover
    /// does not reopen it until the pointer leaves.
    @Test func aClickOnAnEventBarAfterTheDwellClosesIt() {
        h.settings.set(.islandExpandOn, .hover)
        let controller = started()
        h.activities.post(plug)
        #expect(bezel)
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell)
        surface.events.clicked()
        #expect(!bezel && !everExpanded)
        surface.events.moved(CGPoint(x: 610, y: 950))
        surface.events.moved(CGPoint(x: 615, y: 950))         // a real move: still no reopen until it leaves
        h.scheduler.advance(by: 1)
        #expect(!bezel)
        surface.events.exited()
        h.scheduler.advance(by: 5)
        #expect(!bezel)                                  // nothing pinned it
        controller.stop()
    }

    @Test func noAutoExpansionInFullScreen() {
        let controller = started()
        h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                 ownerPID: 77, ownerName: "Game"))
        h.system.send(.spaceChanged)
        h.activities.post(plug)
        #expect(!bezel && !everExpanded)
        controller.stop()
    }

    @Test func noAutoExpansionWithAnAutoHiddenBar() {
        h.system.menuBarAutoHides = true
        let controller = started()
        h.system.send(.spaceChanged)
        h.activities.post(plug)
        #expect(!bezel && !everExpanded)
        controller.stop()
    }

    @Test func noAutoExpansionWithoutANotchAndAClickOpensTheCardThere() {
        h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true)]
        h.system.primaryScreenHeight = 1080
        let controller = started()
        h.activities.post(plug)
        #expect(!bezel && !everExpanded)
        surface.events.clicked()
        #expect(mode?.isExpanded == true)                // the pill's card, as before
        controller.stop()
    }

    @Test func noAutoExpansionInFocus() {
        let controller = started()
        h.hub.publish("system.focus", .text("Work"))
        h.activities.post(plug)
        #expect(!bezel)
        surface.events.clicked()                         // a click still shows it
        #expect(bezel)
        controller.stop()
    }

    @Test func theSettleIsAOneShotThatStopCancels() {
        let controller = started()
        h.activities.post(plug)
        #expect(controller.isAutoBezelActive)
        controller.stop()
        #expect(controller.diagnostics == .off)
    }
}
