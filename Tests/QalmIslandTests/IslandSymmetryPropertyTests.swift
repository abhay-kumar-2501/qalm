import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// A small seeded generator (SplitMix64): the same seed, the same inputs, on every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Checks one shape against the one width rule: centered on the notch (left reach == right reach
/// within 0.5 pt), its top edge on the top of the screen across its whole width (one rectangle,
/// no neck: nothing floats under the menu bar), square or equal top corners.
@MainActor func expectSymmetric(_ mode: IslandMode, _ geometry: IslandGeometry, _ label: String,
                                sourceLocation: SourceLocation = #_sourceLocation) {
    guard let notch = geometry.notch else {
        let rect = geometry.rect(for: mode)
        #expect(abs(rect.midX - geometry.frame.midX) <= 0.5, "\(label): pill off center", sourceLocation: sourceLocation)
        return
    }
    let rect = geometry.rect(for: mode)
    let left = notch.minX - rect.minX, right = rect.maxX - notch.maxX
    #expect(abs(left - right) <= 0.5, "\(label): left \(left) right \(right) \(mode)", sourceLocation: sourceLocation)
    #expect(rect.maxY == geometry.frame.maxY, "\(label): top \(rect.maxY)", sourceLocation: sourceLocation)
    #expect(rect.contains(notch), "\(label)", sourceLocation: sourceLocation)
    let shape = geometry.shape(for: mode)
    if let neck = shape.neck {
        // The card beside a status item or privacy indicator (never covered): a neck centered on
        // the notch inside the band, flush with the top, the body below it; nothing floats.
        guard case .expanded = mode else {
            Issue.record("\(label): only the card has a neck", sourceLocation: sourceLocation)
            return
        }
        let parts = geometry.visibleRects(for: mode)
        let band = parts.first ?? .zero
        #expect(abs((band.midX) - notch.midX) <= 0.5, "\(label): neck off center", sourceLocation: sourceLocation)
        #expect(band.maxY == geometry.frame.maxY && band.contains(notch), "\(label)", sourceLocation: sourceLocation)
        #expect(abs(neck.midX - rect.width / 2) <= 0.5, "\(label)", sourceLocation: sourceLocation)
        #expect(parts.count == 2 && parts[1].maxY == band.minY, "\(label): body detached", sourceLocation: sourceLocation)
    } else {
        #expect(geometry.visibleRects(for: mode) == [rect], "\(label): a part floats", sourceLocation: sourceLocation)
    }
    #expect(shape.centerOffset == 0 && shape.topRadius == shape.rightTopRadius, "\(label)", sourceLocation: sourceLocation)
}

/// The never-cover rule (design spec 6, PR 1b): no part of the Island's shape in `mode` overlaps
/// a privacy indicator or a system status item, in any state; an app's item only under the
/// 3-second event bar (`eventBar`).
@MainActor func expectNeverCovers(_ mode: IslandMode, _ geometry: IslandGeometry, windows: [IslandWindowInfo],
                                  primaryHeight: CGFloat, eventBar: Bool, menus: IslandMenuTitles? = nil, _ label: String,
                                  sourceLocation: SourceLocation = #_sourceLocation) {
    let parts = geometry.visibleRects(for: mode)
    // The frontmost app's menu titles, in every state (the event bar too). What lies behind the
    // notch itself is not on screen (a random fixture may put a title there).
    for title in menus?.frames ?? [] {
        let rect = MenuBarOccupancy.appKitRect(fromCG: title, primaryHeight: primaryHeight)
        for part in parts {
            let overlap = part.intersection(rect)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            let hidden = geometry.notch.map { overlap.minX >= $0.minX - 0.5 && overlap.maxX <= $0.maxX + 0.5 } ?? false
            #expect(hidden, "\(label): \(mode) covers the menu title at \(rect)", sourceLocation: sourceLocation)
        }
    }
    for item in MenuBarOccupancy.statusItems(windows, primaryHeight: primaryHeight) {
        if item.kind == .thirdParty, eventBar { continue }
        if let notch = geometry.notch, item.rect.minX >= notch.minX - 0.5, item.rect.maxX <= notch.maxX + 0.5 { continue }
        for part in parts {
            let overlap = part.intersection(item.rect)
            #expect(overlap.isNull || overlap.width <= 0 || overlap.height <= 0,
                    "\(label): \(mode) covers \(item.kind) at \(item.rect)", sourceLocation: sourceLocation)
        }
    }
}

/// The one width rule over thousands of seeded-random inputs (screen and notch widths, menu ends
/// from 0 to past the notch, status-item starts, Accessibility known or not, every content shape,
/// every state): left == right within 0.5 pt, flush with the top, nothing floating, and at least
/// 36 pt per side whenever a live activity shows beside the notch.
@MainActor @Suite struct IslandSymmetryPropertyTests {
    /// `bandExtra`: the menu bar band as tall as the notch (0) or 1 pt taller (this Mac, measured).
    @Test(arguments: [0, 1] as [CGFloat])
    func everyPlannedShapeIsSymmetricFlushAndWideEnough(bandExtra: CGFloat) {
        var rng = SeededGenerator(seed: 0x51A7_D0C5 &+ UInt64(bandExtra))
        for i in 0..<2500 {
            let width = CGFloat(Int.random(in: 1000...2560, using: &rng))
            let notchWidth = CGFloat(Int.random(in: 100...260, using: &rng))
            let notchHeight = CGFloat(Int.random(in: 28...38, using: &rng))
            let notchMinX = ((width - notchWidth) / 2).rounded(.down)
            let screen = notchedScreen(width: width, height: 900, notchMinX: notchMinX, notchWidth: notchWidth,
                                       safeTop: notchHeight, band: notchHeight + bandExtra)
            let geometry = IslandGeometry(screen: screen)
            guard let notch = geometry.notch else { Issue.record("no notch"); continue }
            let menuEnd: CGFloat? = Bool.random(using: &rng) || Bool.random(using: &rng)
                ? CGFloat.random(in: 0...(notch.minX + 60), using: &rng) : nil
            let menuSpan = menuEnd.map { max(0, notch.minX - $0) }
            let statusStart: CGFloat? = Int.random(in: 0..<5, using: &rng) > 0
                ? CGFloat.random(in: (notch.maxX - 10)...width, using: &rng) : nil
            let statusSpan = statusStart.map { max(0, $0 - notch.maxX) }
            let content = IslandWingContent(left: CGFloat.random(in: 10...26, using: &rng),
                                            right: Bool.random(using: &rng) ? 0 : CGFloat.random(in: 8...90, using: &rng),
                                            compactRight: CGFloat.random(in: 6...60, using: &rng),
                                            bar: Bool.random(using: &rng), smallLeft: CGFloat.random(in: 8...14, using: &rng))
            let label = "#\(i) w\(width) notch\(notchWidth) menus\(String(describing: menuSpan)) status\(String(describing: statusSpan))"

            // Unread menus (nil) reach the notch, as the controller counts them.
            let left = menuSpan ?? 0
            let live = IslandPlanner.liveWings(content, leftSpan: left, rightSpan: statusSpan)
            expectSymmetric(live, geometry, label + " live")
            let ear = IslandConstants.peekTopRadius
            let room = [IslandPlanner.room(left), IslandPlanner.room(statusSpan)].compactMap { $0 }.min() ?? .infinity
            switch live {
            case .wings(let wings):
                #expect(wings.side >= IslandPlanner.liveWingMinimum, "\(label)")
                #expect(wings.side + ear <= room, "\(label): \(wings.side) past the room \(room)")   // never covers
            case .closed:
                #expect(room - ear < IslandPlanner.liveWingMinimum, "\(label): closed with \(room) pt free")
            default:
                Issue.record("\(label): a live activity is wings or the notch, got \(live)")
            }

            for idle in [false, true] {
                let measured = IslandPlanner.collapsedMode(content, leftSpan: menuSpan, rightSpan: statusSpan, idle: idle,
                                                           allowsBelow: !idle)
                expectSymmetric(measured, geometry, label + " measured idle \(idle)")
            }
            let bezel = IslandPlanner.bezel(notch: notch, frame: geometry.frame, leftSpan: menuSpan, rightSpan: statusSpan)
            #expect(bezel.side >= IslandPlanner.liveWingMinimum, "\(label)")
            #expect(bezel.height <= notch.height + 8)
            expectSymmetric(.bezel(bezel), geometry, label + " bezel")            // also the hover state
            expectSymmetric(.expanded(height: CGFloat.random(in: 100...240, using: &rng), side: bezel.side), geometry,
                            label + " card")
            // The card hangs from the bar, as wide as it and never narrower than the default card.
            let cardSide = max(bezel.side, geometry.expandedSide)
            expectSymmetric(.expanded(height: 160, side: cardSide), geometry, label + " wide card")
            #expect(geometry.rect(for: .expanded(height: 160, side: cardSide)).width >= geometry.rect(for: .bezel(bezel)).width)
        }
    }

    // MARK: The controller, end to end

    static let kinds: [Activity] = [
        Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 30), glyph: ActivityGlyph(symbol: "bolt.fill"),
                 readout: .text("96 W"), title: "Charger connected"),
        IslandNeverCoverTests.music,
        Activity(id: "privacy.call", kind: .privacy, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "video.fill"),
                 readout: .stopwatch(since: t0), title: "FaceTime", subtitle: "On a call"),
        Activity(id: "timer.running.tea", kind: .timer, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "timer", progress: 0.3),
                 readout: .countdown(until: t0.addingTimeInterval(300)), title: "Tea"),
        Activity(id: IslandContentModel.keepAwakeID, kind: .keepAwake, lifetime: .ongoing,
                 glyph: ActivityGlyph(symbol: "cup.and.saucer"), readout: .text("Awake"), title: "Keep awake is on"),
        Activity(id: "notice.update", kind: .notice, lifetime: .transient(seconds: 30), glyph: ActivityGlyph(symbol: "bell"),
                 title: "Update ready", subtitle: "Restart to finish"),
        islandActivity("audio.volume", .audio, .transient(seconds: 30), readout: .level(0.5)),
        islandActivity("timer.finished.a", .timer, .transient(seconds: 30), urgency: .urgent, readout: .text("Done")),
    ]

    enum State: CaseIterable { case compact, bezel, hover, card, event }

    /// One run: a screen, the menus, the status items, the readout, an activity, a state.
    static func run(screen: IslandScreen, menuEnd: CGFloat?, statusStart: CGFloat?, readout: Bool, activity: Activity?,
                    state: State, label: String, fullScreen: Bool = false, autoHides: Bool = false,
                    autoBezel: Bool = true, extraItems: [IslandWindowInfo] = []) {
        let h = IslandHarness(autoBezel: autoBezel)
        h.settings.set(.islandExpandOn, state == .hover ? .hover : .click)
        h.system.screens = [screen]
        h.system.primaryScreenHeight = screen.frame.height
        h.system.menuBarAutoHides = autoHides
        h.system.menuEdge = menuEnd.map { IslandMenuTitles(maxX: $0, cgY: 0) }
        h.system.windows = statusStart.map { [IslandWindowInfo(number: 99, layer: 25, bounds: CGRect(x: $0, y: 0, width: 40, height: 24),
                                                                ownerPID: 400, ownerName: "Control Center")] } ?? []
        h.system.windows += extraItems
        if fullScreen {
            h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(origin: .zero, size: screen.frame.size),
                                                     ownerPID: 77, ownerName: "Game"))
        }
        let controller = h.makeController()
        controller.start()
        h.system.send(.spaceChanged)
        if readout { controller.fallbackText = "21.6W 41°C 82%" }
        if let activity { h.activities.post(activity) }
        let surface = h.surfaces.live[0]
        switch state {
        case .compact: h.scheduler.advance(by: IslandConstants.bezelSeconds + 0.1)
        case .event: break
        case .bezel: surface.events.clicked()
        case .hover:
            surface.events.entered()
            h.scheduler.advance(by: IslandConstants.hoverDwell)
        case .card: surface.openCard()
        }
        let geometry = surface.display.geometry
        let mode = surface.display.mode
        expectSymmetric(mode, geometry, "\(label) \(state) \(activity?.id ?? "idle") readout \(readout)")
        if !fullScreen, !autoHides {
            expectNeverCovers(mode, geometry, windows: h.system.windows, primaryHeight: screen.frame.height,
                              eventBar: state == .event && mode.isBezel, menus: h.system.menuEdge,
                              "\(label) \(state) \(activity?.id ?? "idle")")
            // Menus not read: nothing beside the notch inside the menu bar, whatever the state.
            if h.system.menuEdge == nil, let notch = geometry.notch {
                for part in geometry.visibleRects(for: mode) where overlaps(part, geometry.band) {
                    #expect(part.minX >= notch.minX - 0.5 && part.maxX <= notch.maxX + 0.5,
                            "\(label) \(state): \(mode) reaches past the notch with unread menus")
                }
            }
        }
        let liveBeside = activity != nil && !fullScreen && !autoHides && geometry.notch != nil
            && controller.content.presentation.primary != nil && !controller.content.collapsedFaceIsIdle
            // An urgent item keeps the measured planner (it may take the strip under the notch).
            && controller.content.presentation.primary?.rank.islandClass != .urgent
        if liveBeside, let notch = geometry.notch, !mode.isClosed {
            let rect = geometry.rect(for: mode)
            #expect(notch.minX - rect.minX >= IslandPlanner.liveWingMinimum, "\(label) \(state): \(mode)")
        }
        controller.stop()
    }

    @Test(arguments: [0, 1] as [CGFloat])
    func theControllerKeepsEveryStateSymmetric(bandExtra: CGFloat) {
        var rng = SeededGenerator(seed: 0xB0BA_CAFE &+ UInt64(bandExtra))
        for i in 0..<150 {
            let width = [1000, 1280, 1470, 1512, 1710, 2056].randomElement(using: &rng)!
            let notchWidth = CGFloat(Int.random(in: 100...220, using: &rng))
            let w = CGFloat(width)
            let notchMinX = ((w - notchWidth) / 2).rounded(.down)
            let screen = notchedScreen(width: w, height: 800, notchMinX: notchMinX, notchWidth: notchWidth, safeTop: 32, band: 32 + bandExtra)
            let menuEnd: CGFloat? = Bool.random(using: &rng) ? CGFloat.random(in: 0...(notchMinX + 40), using: &rng) : nil
            let statusStart: CGFloat? = Bool.random(using: &rng)
                ? CGFloat.random(in: (notchMinX + notchWidth)...(w - 40), using: &rng) : nil
            // A privacy indicator beside the notch, mid-bar or far right, or none; an app's item too.
            var extra: [IslandWindowInfo] = []
            let notchMaxX = notchMinX + notchWidth
            if Bool.random(using: &rng) {
                let x = [notchMaxX + CGFloat.random(in: 0...6, using: &rng), notchMaxX + CGFloat.random(in: 20...120, using: &rng),
                         w - 120].randomElement(using: &rng)!
                extra.append(privacyIndicator(x: min(x, w - 40)))
            }
            if Bool.random(using: &rng) {
                extra.append(appItem(x: CGFloat.random(in: notchMaxX...(w - 40), using: &rng)))
            }
            Self.run(screen: screen, menuEnd: menuEnd, statusStart: statusStart, readout: Bool.random(using: &rng),
                activity: Bool.random(using: &rng) || Bool.random(using: &rng) ? Self.kinds.randomElement(using: &rng) : nil,
                state: State.allCases.randomElement(using: &rng)!, label: "#\(i) w\(width) menus \(String(describing: menuEnd)) extra \(extra.map(\.bounds.minX))",
                autoBezel: i % 2 == 0, extraItems: extra)
        }
    }

    // MARK: Fixtures

    /// The user's screenshot: a 1000 pt display (@2x), the notch 450 to 550, Messages frontmost
    /// (menus end at 365 pt), the battery card open. The band on the bezel was 0 pt left, 65 pt
    /// right, and the card joined it through an off-center neck.
    static let messages = notchedScreen(width: 1000, height: 646, notchMinX: 450, notchWidth: 100, safeTop: 32, band: 32)

    @Test func theMessagesCaseIsSymmetricInEveryState() {
        for state in State.allCases {
            for readout in [false, true] {
                for activity in [nil] + Self.kinds {
                    Self.run(screen: Self.messages, menuEnd: 365, statusStart: 700, readout: readout, activity: activity,
                             state: state, label: "messages")
                }
            }
        }
    }

    @Test func theClaudeMenusCaseIsSymmetric() {
        for state in State.allCases {
            for activity in [nil, Self.kinds[0], Self.kinds[1]] {
                Self.run(screen: Self.messages, menuEnd: 440, statusStart: 560, readout: true, activity: activity,
                         state: state, label: "claude menus")
            }
        }
    }

    @Test func otherDisplaysAndModesAreSymmetric() {
        let external = plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true)
        for state in State.allCases {
            for activity in [nil, Self.kinds[0], Self.kinds[1], Self.kinds[7]] {
                Self.run(screen: defaultBuiltIn, menuEnd: 300, statusStart: 1100, readout: true, activity: activity,
                         state: state, label: "MBA 1470")
                Self.run(screen: external, menuEnd: 300, statusStart: 1700, readout: false, activity: activity,
                         state: state, label: "external without a notch")
                Self.run(screen: defaultBuiltIn, menuEnd: nil, statusStart: nil, readout: false, activity: activity,
                         state: state, label: "full screen", fullScreen: true)
                Self.run(screen: defaultBuiltIn, menuEnd: 500, statusStart: 1000, readout: true, activity: activity,
                         state: state, label: "auto-hidden bar", autoHides: true)
            }
        }
    }

    /// A second display (Island on all displays) and Stage Manager (its strip is ordinary windows
    /// at the left edge): each Island stays symmetric.
    @Test func aSecondDisplayAndStageManagerStaySymmetric() {
        let h = IslandHarness(autoBezel: true)
        h.settings.set(.islandDisplay, .all)
        h.system.screens = [defaultBuiltIn, plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080), id: 7)]
        for n in 0..<4 {
            h.system.windows.append(IslandWindowInfo(number: 200 + n, layer: 0, bounds: CGRect(x: 8, y: 120 + 90 * CGFloat(n), width: 70, height: 60),
                                                     ownerPID: 500, ownerName: "WindowManager"))
        }
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.kinds[0])
        for surface in h.surfaces.live { expectSymmetric(surface.display.mode, surface.display.geometry, "display \(surface.display.screen.id)") }
        h.surfaces.live[0].events.clicked()
        h.surfaces.live[0].events.openDetails()
        for surface in h.surfaces.live { expectSymmetric(surface.display.mode, surface.display.geometry, "card \(surface.display.screen.id)") }
        controller.stop()
    }
}

/// The microphone or camera indicator as the window list shows it on macOS 26 with names readable
/// (Control Center's "AudioVideoModule"), CG coordinates.
func privacyIndicator(x: CGFloat, width: CGFloat = 36, named: Bool = true) -> IslandWindowInfo {
    IslandWindowInfo(number: 700, layer: 25, bounds: CGRect(x: x, y: 0, width: width, height: 24), ownerPID: 400,
                     ownerName: "Control Center", name: named ? "AudioVideoModule" : nil,
                     ownerBundleID: "com.apple.controlcenter")
}

/// An app's own status item (macOS 26 names it "Item-0" in Control Center), CG coordinates.
func appItem(x: CGFloat, width: CGFloat = 30) -> IslandWindowInfo {
    IslandWindowInfo(number: 701, layer: 25, bounds: CGRect(x: x, y: 0, width: width, height: 24), ownerPID: 400,
                     ownerName: "Control Center", name: "Item-0", ownerBundleID: "com.apple.controlcenter")
}
