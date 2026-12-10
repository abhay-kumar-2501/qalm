import AppKit
import CoreGraphics
import QalmCore
import SwiftUI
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
                        notch: notch, isBuiltIn: true, isMain: true, scale: 2)
}

func plainScreen(_ frame: CGRect, band: CGFloat = 25, id: UInt32 = 2, isMain: Bool = false) -> IslandScreen {
    IslandScreen(id: id, frame: frame, visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - band),
                 notch: nil, isBuiltIn: false, isMain: isMain, scale: 2)
}

/// This Mac: 1470 × 956, notch x 646 to 825 (179 × 32), menu bar band 32 (a notched display's menu bar is the notch's height).
let defaultBuiltIn = notchedScreen(width: 1470, height: 956, notchMinX: 646, notchWidth: 179, safeTop: 32, band: 32)
/// "More Space" and "Larger Text" style modes: the notch rectangle changes with the mode.
let moreSpace = notchedScreen(width: 1710, height: 1112, notchMinX: 751, notchWidth: 208, safeTop: 37, band: 37)
let largerText = notchedScreen(width: 1280, height: 832, notchMinX: 562, notchWidth: 156, safeTop: 28, band: 28)

/// Every mode the shape can be in, at the sizes the planner produces.
let everyMode: [IslandMode] = [
    .closed, .wings(wing: IslandConstants.minimumWing, strip: 0), .wings(wing: 60, strip: IslandConstants.barStrip),
    .wings(wing: IslandConstants.maximumWing, strip: 0), .below(ear: 0), .below(ear: IslandConstants.peekTopRadius),
    .expanded(height: IslandConstants.expandedMinHeight), .expanded(height: IslandConstants.expandedMaxHeight),
    .bezel(IslandBezel(side: IslandPlanner.liveWingMinimum, height: 40)), .bezel(IslandBezel(side: 180, height: 40)),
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
    }

    @Test func thisMacsNotch() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        #expect(geometry.core == CGRect(x: 646, y: 924, width: 179, height: 32))
        #expect(geometry.bandBottom == 924)
        #expect(geometry.pill == nil)
        // Expanded: 419 wide (the 420 wanted, kept centred on whole points), top at the screen top.
        let open = geometry.rect(for: .expanded(height: 160))
        #expect(open == CGRect(x: 526, y: 796, width: 419, height: 160))
        #expect(geometry.panelFrame(for: .expanded(height: 160)) == open)     // no shadow room: exactly the shape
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
        }
    }

    @Test func radiiFollowTheSpec() {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let closed = geometry.shape(for: .closed)
        #expect(closed.topRadius == 0 && closed.bottomRadius == 10)    // the cutout itself: no ear
        let peek = geometry.shape(for: .wings(wing: 40, strip: 0))
        #expect(peek.topRadius == 7 && peek.bottomRadius == 10)        // flat wings: the cutout's corner
        let open = geometry.shape(for: .expanded(height: 160))
        #expect(open.topRadius == 0 && open.bottomRadius == 22)       // square top: flush with the top edge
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

    /// The card is one width from the top of the screen down: its top edge is flush with the top
    /// of the screen across its whole width (nothing floats under the menu bar), it is centered on
    /// the notch, and it covers any wings it opened from (a pointer resting on one stays inside).
    @Test func theCardIsOneWidthFromTheTop() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        let collapsed = geometry.rect(for: .wings(IslandWings(left: 90, right: 90, strip: 0)))
        let open = IslandMode.expanded(height: 160)
        let card = geometry.rect(for: open)
        #expect(geometry.visibleRects(for: open) == [card])
        #expect(geometry.shape(for: open).neck == nil)
        #expect(card.maxY == defaultBuiltIn.frame.maxY)
        #expect(abs((notch.minX - card.minX) - (card.maxX - notch.maxX)) <= 0.5)
        #expect(card.minX <= collapsed.minX && card.maxX >= collapsed.maxX)
        #expect(geometry.acceptsMouse(CGPoint(x: collapsed.maxX - 3, y: notch.midY), mode: open))
        #expect(!geometry.acceptsMouse(CGPoint(x: card.maxX + 1, y: notch.midY), mode: open))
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
                // The one width rule: both sides within the room of every measured side.
                let room = IslandPlanner.symmetricSide(desired: .greatestFiniteMagnitude,
                                                       leftLimit: IslandPlanner.room(leftSpan),
                                                       rightLimit: IslandPlanner.room(rightSpan))
                #expect(notch.minX - footprint.minX <= room, "\(mode) left")
                #expect(footprint.maxX - notch.maxX <= room, "\(mode) right")
                #expect(abs((notch.minX - footprint.minX) - (footprint.maxX - notch.maxX)) <= 0.5, "\(mode)")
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
        let smallest = IslandExpandedLayout(topInset: 33, header: 32)
        let largest = IslandExpandedLayout(topInset: 33, header: 64, extraLine: 14, bar: true, readoutLine: 14,
                                           trayRows: 3, actions: true)
        #expect(smallest.height == IslandConstants.expandedMinHeight)
        #expect(largest.height == IslandConstants.expandedMaxHeight)
        #expect(largest.contentHeight > largest.height)
    }

    /// The one width rule: wings have one side and one ear, so the two sides cannot differ (asked
    /// for 0 and 63, both are 63).
    @Test func bothSidesShareOneWidthAndOneEar() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        let wings = IslandWings(left: 0, right: 63, strip: 0, layout: .symbol(onLeft: false))
        #expect(wings.left == 63 && wings.right == 63 && wings.leftEar == wings.rightEar)
        let rect = geometry.rect(for: .wings(wings))
        #expect(notch.minX - rect.minX == rect.maxX - notch.maxX)
        let spec = geometry.shape(for: .wings(wings))
        #expect(spec.topRadius == spec.rightTopRadius && spec.centerOffset == 0)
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
        root.neck = CGRect(x: 85, y: 0, width: 294, height: 33)             // a neck, if a shape had one
        let rects = root.trackedRects
        #expect(rects.count == 2)
        let top: CGFloat = 174                                             // AppKit y: origin bottom-left
        #expect(rects.contains { $0.contains(CGPoint(x: 370, y: top - 10)) })    // on the right wing
        #expect(!rects.contains { $0.contains(CGPoint(x: 400, y: top - 10)) })   // the band beside it
        #expect(rects.contains { $0.contains(CGPoint(x: 400, y: top - 80)) })    // the body below the band
        #expect(root.hitTest(CGPoint(x: 400, y: top - 10)) == nil)               // goes through to the menu bar
        #expect(!rects.contains { $0.contains(CGPoint(x: 200, y: 5)) })          // the shadow room under it
    }

    /// The panel takes only the shape: no shadow room any more, so a click anywhere outside the
    /// drawn shape (beside the neck, under the body) passes through, as the geometry says.
    @Test func onlyTheShapeTakesTheMouse() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let mode = IslandMode.expanded(height: 160)
        let spec = geometry.shape(for: mode)
        let panel = geometry.panelFrame(for: mode)
        #expect(panel == geometry.rect(for: mode))
        let root = IslandRootView(frame: CGRect(origin: .zero, size: panel.size))
        root.shapeSize = spec.size
        root.neck = spec.neck
        for point in [CGPoint(x: 200, y: 5), CGPoint(x: 10, y: 120), CGPoint(x: 400, y: top(panel) - 10)] {
            let global = CGPoint(x: panel.minX + point.x, y: panel.minY + point.y)
            #expect((root.hitTest(point) != nil) == geometry.acceptsMouse(global, mode: mode), "\(point)")
        }
    }

    private func top(_ panel: CGRect) -> CGFloat { panel.height }
}

/// No Island shape casts a shadow or draws an edge stroke: nothing is drawn outside the shape,
/// neither in the band beside the open shape's neck (S1, V8) nor under its body.
@MainActor @Suite struct IslandShadowTests {
    @Test func theOpenShapeDrawsNothingOutsideItself() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let mode = IslandMode.expanded(height: 160)
        let spec = geometry.shape(for: mode)
        #expect(spec.neck == nil)
        let notch = try #require(geometry.notch)
        let neck = CGRect(x: notch.minX - geometry.rect(for: mode).minX, y: 0, width: notch.width, height: 33)
        let display = IslandDisplayModel(content: IslandContentModel(), screen: defaultBuiltIn)
        display.mode = mode
        let stage = IslandStage(mode: mode, shape: spec, shown: true)
        // Rendered with room under it: a shadow would show there.
        let size = CGSize(width: spec.size.width, height: spec.size.height + 20)
        let view = IslandView(display: display, stage: stage).frame(width: size.width, height: size.height, alignment: .top)
        let alpha = try Self.alphas(of: view, size: size)
        var drawn: [CGPoint] = []
        // The top row is drawn across the whole width (flush with the top of the screen).
        for x in stride(from: 0, to: Int(size.width), by: 2) where alpha(x, 0) == 0 { drawn.append(CGPoint(x: x, y: 0)) }
        _ = neck
        for y in Int(spec.size.height) + 1..<Int(size.height) {
            for x in stride(from: 0, to: Int(size.width), by: 2) where alpha(x, y) > 0 { drawn.append(CGPoint(x: x, y: y)) }
        }
        #expect(drawn.isEmpty, "wrong pixels at \(drawn.prefix(5))")
        #expect(alpha(Int(size.width / 2), Int(spec.size.height) - 4) == 255)   // the body itself is opaque
    }

    /// Renders `view` at 1x and returns its alpha at (x, y), y from the top.
    static func alphas(of view: some View, size: CGSize) throws -> (Int, Int) -> UInt8 {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        #expect(drawn)
        #expect(width == Int(size.width) && height == Int(size.height))
        return { x, y in
            guard x >= 0, y >= 0, x < width, y < height else { return 0 }
            return pixels[(y * width + x) * 4 + 3]
        }
    }
}
