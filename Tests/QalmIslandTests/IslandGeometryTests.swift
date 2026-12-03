import CoreGraphics
import QalmCore
import Testing
@testable import QalmIsland

/// A built-in notched display as `ScreenGeometry` computes it from the auxiliary areas.
func notchedScreen(width: CGFloat, height: CGFloat, notchMinX: CGFloat, notchWidth: CGFloat,
                   safeTop: CGFloat, band: CGFloat, origin: CGPoint = .zero) -> IslandScreen {
    let frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
    let left = CGRect(x: 0, y: height - safeTop, width: notchMinX, height: safeTop)
    let right = CGRect(x: notchMinX + notchWidth, y: height - safeTop, width: width - notchMinX - notchWidth, height: safeTop)
    let notch = ScreenGeometry.notch(frame: frame, safeAreaTop: safeTop, leftArea: left, rightArea: right)
    return IslandScreen(id: 1, frame: frame, visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: width, height: height - band),
                        notch: notch, isBuiltIn: true, isMain: true)
}

func plainScreen(_ frame: CGRect, band: CGFloat = 25, id: UInt32 = 2, isMain: Bool = false) -> IslandScreen {
    IslandScreen(id: id, frame: frame, visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - band),
                 notch: nil, isBuiltIn: false, isMain: isMain)
}

/// This Mac: 1470 × 956, notch x 646 to 825 (179 × 32), menu bar band 33.
let defaultBuiltIn = notchedScreen(width: 1470, height: 956, notchMinX: 646, notchWidth: 179, safeTop: 32, band: 33)
/// "More Space" and "Larger Text" style modes: the notch rectangle changes with the mode.
let moreSpace = notchedScreen(width: 1710, height: 1112, notchMinX: 751, notchWidth: 208, safeTop: 37, band: 38)
let largerText = notchedScreen(width: 1280, height: 832, notchMinX: 562, notchWidth: 156, safeTop: 28, band: 29)

/// Every mode the shape can be in, at the sizes the planner produces.
let everyMode: [IslandMode] = [
    .closed, .wings(wing: IslandConstants.minimumWing, strip: 0), .wings(wing: 60, strip: IslandConstants.barStrip),
    .wings(wing: IslandConstants.maximumWing, strip: 0), .below(ear: 0), .below(ear: IslandConstants.peekTopRadius),
    .expanded(height: IslandConstants.expandedMinHeight), .expanded(height: IslandConstants.expandedMaxHeight),
]

/// Spec 6.6 items 1 and 2, and the one-shape rule: the Island is one continuous shape whose top
/// edge is the top of the screen and which contains the notch, in every mode.
@Suite struct IslandGeometryTests {
    @Test(arguments: [defaultBuiltIn, moreSpace, largerText])
    func closedShapeIsExactlyTheNotch(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.core)
        #expect(geometry.rect(for: .closed) == notch)
        #expect(geometry.panelFrame(for: .closed) == notch)
        #expect(geometry.shape(for: .closed).size == notch.size)
        #expect(!geometry.shape(for: .closed).shadow)          // no shadow while closed
    }

    @Test func thisMacsNotch() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        #expect(geometry.core == CGRect(x: 646, y: 924, width: 179, height: 32))
        #expect(geometry.bandBottom == 923)
        #expect(geometry.pill == nil)
        // Expanded: 419 wide (the 420 wanted, kept centred on whole points), top at the screen top.
        let open = geometry.rect(for: .expanded(height: 160))
        #expect(open == CGRect(x: 526, y: 796, width: 419, height: 160))
        #expect(geometry.panelFrame(for: .expanded(height: 160)) == CGRect(x: 526, y: 782, width: 419, height: 174))
        // Wings of 50 pt: the notch, 50 pt of content and the 7 pt ear each side.
        #expect(geometry.rect(for: .wings(wing: 50, strip: 0)) == CGRect(x: 589, y: 924, width: 293, height: 32))
        #expect(geometry.rect(for: .wings(wing: 50, strip: 6)) == CGRect(x: 589, y: 918, width: 293, height: 38))
        #expect(geometry.rect(for: .below(ear: 7)) == CGRect(x: 639, y: 902, width: 193, height: 54))
    }

    @Test(arguments: [defaultBuiltIn, moreSpace, largerText])
    func everyModeHangsFromTheTopOfTheScreenAndContainsTheNotch(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.core)
        for mode in everyMode {
            let rect = geometry.rect(for: mode)
            #expect(rect.maxY == screen.frame.maxY, "\(mode): top edge \(rect.maxY)")
            #expect(rect.contains(notch), "\(mode)")
            #expect(rect.midX == notch.midX, "\(mode): centred on the notch")
            #expect(rect.minX == rect.minX.rounded(), "\(mode): whole points")
            #expect(geometry.panelFrame(for: mode).maxY == screen.frame.maxY, "\(mode): the panel too")
            let shape = geometry.shape(for: mode)
            #expect(shape.concaveTop)
            #expect(shape.size == rect.size)
            #expect(shape.shadow == mode.isExpanded)
        }
    }

    @Test func radiiFollowTheSpec() {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let closed = geometry.shape(for: .closed)
        #expect(closed.topRadius == 6 && closed.bottomRadius == 10)
        let peek = geometry.shape(for: .wings(wing: 40, strip: 0))
        #expect(peek.topRadius == 7 && peek.bottomRadius == 12)
        let open = geometry.shape(for: .expanded(height: 160))
        #expect(open.topRadius == 12 && open.bottomRadius == 22)
    }

    /// The shape's path: the top edge is the screen top across the whole width (the ears flare
    /// into the menu bar), the body under the ears is inset by the top radius, and the closed
    /// shape stays inside the notch.
    @Test func outlineTouchesTheTopEdgeAcrossItsWidth() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 44)
        let path = IslandShape(topRadius: 8, bottomRadius: 14, concaveTop: true).path(in: rect)
        #expect(path.boundingRect.minY == 0)
        #expect(abs(path.boundingRect.width - 300) < 0.01)
        #expect(path.contains(CGPoint(x: 150, y: 0.5)))           // the top edge itself
        #expect(path.contains(CGPoint(x: 3, y: 0.2)))             // the ear meets the top edge
        #expect(!path.contains(CGPoint(x: 3, y: 20)))             // the body below the ear is inset
        #expect(path.contains(CGPoint(x: 150, y: 43)))
        let closed = IslandShape(topRadius: 6, bottomRadius: 10, concaveTop: true)
            .path(in: CGRect(x: 0, y: 0, width: 179, height: 32))
        #expect(CGRect(x: 0, y: 0, width: 179, height: 32).contains(closed.boundingRect))
    }

    /// Round 2 H: unequal wings. One side may be only the ear; the shape still hangs from the top
    /// edge, contains the notch, and says how far it is off the notch's center.
    @Test func unequalWingsKeepToTheSideWithRoom() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let right = IslandMode.wings(IslandWings(left: 0, right: 63, strip: 0, layout: .right))
        #expect(geometry.rect(for: right) == CGRect(x: 639, y: 924, width: 256, height: 32))
        #expect(geometry.shape(for: right).centerOffset == 31.5)
        #expect(geometry.panelFrame(for: right) == geometry.rect(for: right))
        let left = IslandMode.wings(IslandWings(left: 63, right: 0, strip: 0, layout: .left))
        #expect(geometry.rect(for: left) == CGRect(x: 576, y: 924, width: 256, height: 32))
        #expect(geometry.shape(for: left).centerOffset == -31.5)
        #expect(geometry.shape(for: .wings(wing: 40, strip: 0)).centerOffset == 0)
    }

    /// B6: the expanded outline keeps to the notch inside the band and widens below it.
    @Test func expandedOutlineIsNarrowInTheBand() {
        let rect = CGRect(x: 0, y: 0, width: 419, height: 160)
        let path = IslandShape(topRadius: 12, bottomRadius: 22, concaveTop: true, neckMinX: 108, neckWidth: 203,
                               neckHeight: 33)
            .path(in: rect)
        #expect(path.contains(CGPoint(x: 209, y: 5)))          // the neck, under the notch
        #expect(!path.contains(CGPoint(x: 30, y: 10)))         // the band beside the notch stays clear
        #expect(!path.contains(CGPoint(x: 390, y: 10)))
        #expect(path.contains(CGPoint(x: 30, y: 100)))         // the body below the band is full width
        #expect(path.contains(CGPoint(x: 390, y: 100)))
        // A neck as wide as the shape is the plain outline.
        let plain = IslandShape(topRadius: 12, bottomRadius: 22, concaveTop: true, neckWidth: 419, neckHeight: 160)
            .path(in: rect)
        #expect(plain.contains(CGPoint(x: 30, y: 20)))
        #expect(plain.boundingRect == IslandShape(topRadius: 12, bottomRadius: 22, concaveTop: true).path(in: rect).boundingRect)
    }

    /// Nit: the shoulders melt away as the neck widens instead of popping at the end of a close:
    /// a neck one point in from the edge is within a point of the plain outline everywhere.
    @Test func theNeckMeltsIntoThePlainOutlineContinuously() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 120)
        let plain = IslandShape(topRadius: 12, bottomRadius: 22, concaveTop: true).path(in: rect)
        let almost = IslandShape(topRadius: 12, bottomRadius: 22, concaveTop: true, neckMinX: 0.5, neckWidth: 299,
                                 neckHeight: 33).path(in: rect)
        var y: CGFloat = 1
        while y < 119 {
            var x: CGFloat = 1
            while x < 299 {
                let p = CGPoint(x: x, y: y)
                if plain.contains(p) != almost.contains(p) {
                    // Only points right at an edge may differ.
                    let near = [CGPoint(x: x - 1.5, y: y), CGPoint(x: x + 1.5, y: y), CGPoint(x: x, y: y - 1.5),
                                CGPoint(x: x, y: y + 1.5)].contains { plain.contains($0) != plain.contains(p) }
                    #expect(near, "\(p)")
                }
                x += 1
            }
            y += 1
        }
    }

    /// B6 and the hover-loop fix: inside the band the open shape covers the wings it opened from
    /// (so a pointer resting on a wing stays inside), and nothing else of the band.
    @Test func theOpenNeckKeepsTheWingsItOpenedFrom() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        let wings = IslandMode.wings(IslandWings(left: 28, right: 73, strip: 0))
        let collapsed = geometry.rect(for: wings)
        let open = IslandMode.expanded(height: 160, neck: IslandNeck(left: notch.minX - collapsed.minX,
                                                                     right: collapsed.maxX - notch.maxX))
        let neck = try #require(geometry.expandedNeck(open))
        #expect(neck.minX == collapsed.minX && neck.maxX == collapsed.maxX)
        // A pointer resting on the right wing, near its outer edge, is still inside once open.
        let resting = CGPoint(x: collapsed.maxX - 3, y: notch.midY)
        #expect(geometry.visibleRects(for: open).contains { $0.contains(resting) })
        #expect(geometry.acceptsMouse(resting, mode: open))
        // The band beyond the wings is not the Island's: clicks there reach the menu bar.
        let beside = CGPoint(x: collapsed.maxX + 20, y: notch.midY)
        #expect(!geometry.acceptsMouse(beside, mode: open))
        #expect(geometry.acceptsMouse(CGPoint(x: collapsed.maxX + 20, y: geometry.bandBottom - 20), mode: open))
        // Opened from the bare notch: the neck is the notch and its ears.
        let plainNeck = try #require(geometry.expandedNeck(.expanded(height: 160)))
        #expect(plainNeck.width == notch.width + 2 * IslandConstants.openTopRadius)
    }

    /// For every point of a 1 pt grid across the menu bar band, `acceptsMouse` is true only inside
    /// the Island's visible shape: exactly the notch while closed.
    @Test(arguments: [defaultBuiltIn, moreSpace, largerText])
    func bandGridAcceptsOnlyInsideTheShape(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.core)
        for mode in everyMode {
            let shape = geometry.rect(for: mode)
            var y = geometry.bandBottom
            while y <= geometry.frame.maxY {
                var x = geometry.frame.minX
                while x <= geometry.frame.maxX {
                    let point = CGPoint(x: x, y: y)
                    let accepts = geometry.acceptsMouse(point, mode: mode)
                    // Expanded: only its neck inside the band (B6); clicks beside it go to the menu bar.
                    let expected = mode.isClosed ? notch.contains(point)
                        : geometry.visibleRects(for: mode).contains { $0.contains(point) }
                    #expect(accepts == expected, "\(mode) at \(point)")
                    if accepts != expected { return }
                    x += 1
                }
                y += 1
            }
        }
    }

    /// The collapsed shape never reaches a menu title or status item the occupancy rule knows
    /// about: whatever the free spans, its band footprint stays within them (minus the margin).
    @Test(arguments: [CGFloat?.none, 20, 44, 80, 200])
    func collapsedShapeStaysInsideTheFreeSpans(leftSpan: CGFloat?) throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.core)
        for rightSpan: CGFloat? in [nil, 10, 60, 300] {
            for right: CGFloat in [10, 40, 90, 200] {
                let content = IslandWingContent(left: 18, right: right, bar: right > 50)
                let mode = IslandPlanner.collapsedMode(content, leftSpan: leftSpan, rightSpan: rightSpan)
                let footprint = geometry.rect(for: mode).intersection(geometry.band)
                let leftRoom = IslandPlanner.available(leftSpan)
                let rightRoom = IslandPlanner.available(rightSpan)
                #expect(notch.minX - footprint.minX <= leftRoom, "\(mode) left")
                #expect(footprint.maxX - notch.maxX <= rightRoom, "\(mode) right")
            }
        }
    }

    @Test(arguments: [plainScreen(CGRect(x: -1920, y: 0, width: 1920, height: 1080)),
                      plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080)),
                      plainScreen(CGRect(x: 0, y: 956, width: 1920, height: 1080))])
    func externalDisplayGridNeverAcceptsInTheBand(screen: IslandScreen) {
        let geometry = IslandGeometry(screen: screen)
        #expect(geometry.usesPill)
        for mode in everyMode {
            for rect in geometry.interactiveRects(mode: mode) {
                #expect(!rect.intersects(geometry.band), "\(mode): \(rect)")
                #expect(geometry.frame.contains(rect), "\(mode): \(rect) off the display")
            }
            var y = geometry.bandBottom
            while y <= geometry.frame.maxY {
                var x = geometry.frame.minX
                while x <= geometry.frame.maxX {
                    #expect(!geometry.acceptsMouse(CGPoint(x: x, y: y), mode: mode))
                    x += 4
                }
                y += 1
            }
        }
    }

    @Test func pillIsCentredSixPointsBelowTheBand() throws {
        let screen = plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080), band: 25)
        let geometry = IslandGeometry(screen: screen)
        let pill = try #require(geometry.pill)
        #expect(pill.height == 28)
        #expect(pill.maxY == CGFloat(1049))
        #expect(pill.midX == screen.frame.midX)
        #expect(geometry.rect(for: .below(ear: 0)) == pill)
        // The expanded pill opens downward from the pill's top edge.
        #expect(geometry.rect(for: .expanded(height: 140)).maxY == pill.maxY)
        // Hidden while idle: nothing accepts the mouse.
        #expect(geometry.interactiveRects(mode: .closed, shown: false).isEmpty)
        #expect(geometry.acceptsMouse(CGPoint(x: pill.midX, y: pill.midY), mode: .below(ear: 0)))
    }

    @Test func autoHiddenMenuBarUsesTheNotchHeight() {
        var screen = defaultBuiltIn
        screen.visibleFrame = screen.frame
        let geometry = IslandGeometry(screen: screen)
        #expect(geometry.bandBottom == 924)
        var plain = plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        plain.visibleFrame = plain.frame
        #expect(IslandGeometry(screen: plain).bandHeight == IslandConstants.fallbackBandHeight)
    }

    @Test func localCoordinatesFlipToTopLeft() {
        let window = CGRect(x: 100, y: 200, width: 300, height: 50)
        #expect(IslandGeometry.local(CGRect(x: 110, y: 240, width: 20, height: 10), in: window)
                == CGRect(x: 10, y: 0, width: 20, height: 10))
    }

    @Test func expandedHeightStaysWithinBounds() {
        let smallest = IslandGeometry.expandedHeight(notchHeight: 32, subtitle: false, bar: false, actions: false)
        let largest = IslandGeometry.expandedHeight(notchHeight: 32, subtitle: true, bar: true, actions: true)
        #expect(smallest >= IslandConstants.expandedMinHeight)
        #expect(largest <= IslandConstants.expandedMaxHeight)
        #expect(largest > smallest)
    }

    @Test func displaySelectionFollowsTheSetting() {
        let external = plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080), id: 7, isMain: true)
        var builtIn = defaultBuiltIn
        builtIn.isMain = false
        let both = [builtIn, external]
        #expect(IslandDisplaySelection.select(.notch, screens: both).map(\.id) == [1])
        #expect(IslandDisplaySelection.select(.main, screens: both).map(\.id) == [7])
        #expect(IslandDisplaySelection.select(.all, screens: both).map(\.id) == [1, 7])
        // Lid closed: only the external display, which gets the pill.
        #expect(IslandDisplaySelection.select(.notch, screens: [external]).map(\.id) == [7])
        #expect(IslandDisplaySelection.select(.notch, screens: []).isEmpty)
    }
}

/// The live panel's root view: the tracked and clickable region follows the drawn shape (B6 and
/// the hover-loop fix), so clicks beside the neck are not taken.
@MainActor @Suite struct IslandRootViewTests {
    @Test func trackingAndHitTestingFollowTheNeckAndBody() {
        let root = IslandRootView(frame: CGRect(x: 0, y: 0, width: 419, height: 174))
        root.shapeSize = CGSize(width: 419, height: 160)
        root.neck = CGRect(x: 85, y: 0, width: 294, height: 33)             // the wings it opened from
        let rects = root.trackedRects
        #expect(rects.count == 2)
        let top: CGFloat = 174                                             // AppKit y: origin bottom-left
        #expect(rects.contains { $0.contains(CGPoint(x: 370, y: top - 10)) })    // on the right wing
        #expect(!rects.contains { $0.contains(CGPoint(x: 400, y: top - 10)) })   // the band beside it
        #expect(rects.contains { $0.contains(CGPoint(x: 400, y: top - 80)) })    // the body below the band
        #expect(root.hitTest(CGPoint(x: 400, y: top - 10)) == nil)               // goes through to the menu bar
        #expect(!rects.contains { $0.contains(CGPoint(x: 200, y: 5)) })          // the shadow room under it
    }
}
