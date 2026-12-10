import CoreGraphics
import Testing
@testable import QalmIsland

/// F2: on a notched display the wings, the closed shape and the card's neck are exactly the notch's
/// height (`safeAreaInsets.top`), whether the menu bar band is as tall as the notch or taller (this
/// Mac measures 33 pt beside a 32 pt notch): no 1 or 2 pt step at any edge.
@Suite struct IslandMenuBarHeightTests {
    /// 14" and 16" MacBook Pros at their default and scaled resolutions: (screen, safeAreaInsets.top).
    /// Some with the band equal to the notch, some with it 1 pt taller.
    nonisolated static let displays: [(IslandScreen, CGFloat)] = [
        (notchedScreen(width: 1512, height: 982, notchMinX: 663, notchWidth: 186, safeTop: 32, band: 32), 32),      // 14" default
        (notchedScreen(width: 1512, height: 982, notchMinX: 663, notchWidth: 186, safeTop: 32, band: 33), 32),      // 14" default, taller band
        (notchedScreen(width: 1728, height: 1117, notchMinX: 771, notchWidth: 186, safeTop: 32, band: 32), 32),     // 16" default
        (notchedScreen(width: 1728, height: 1117, notchMinX: 771, notchWidth: 186, safeTop: 32, band: 33), 32),     // 16" default, taller band
        (notchedScreen(width: 1800, height: 1169, notchMinX: 790, notchWidth: 220, safeTop: 38, band: 38), 38),     // 14" More Space
        (notchedScreen(width: 2056, height: 1329, notchMinX: 902, notchWidth: 252, safeTop: 38, band: 39), 38),     // 16" More Space, taller band
        (notchedScreen(width: 1352, height: 878, notchMinX: 580, notchWidth: 170, safeTop: 28, band: 28), 28),      // 14" Larger Text
        (defaultBuiltIn, 32), (moreSpace, 37), (largerText, 28),                                                    // bands 33, 38, 29
    ]

    @MainActor @Test(arguments: IslandMenuBarHeightTests.displays.indices)
    func wingsClosedAndNeckAreTheNotchHeight(index: Int) throws {
        let (screen, safeTop) = Self.displays[index]
        let geometry = IslandGeometry(screen: screen)
        let pixel = 1 / screen.scale
        let notch = try #require(geometry.core)
        #expect(abs(notch.height - safeTop) <= pixel / 2)
        #expect(geometry.bandHeight >= safeTop)
        #expect(abs(geometry.neckHeight - safeTop) <= pixel / 2)
        #expect(abs(geometry.expandedTopInset - safeTop) <= pixel / 2)
        for mode in [IslandMode.closed, .wings(wing: IslandConstants.minimumWing, strip: 0),
                     .wings(wing: IslandConstants.maximumWing, strip: 0)] {
            let rect = geometry.rect(for: mode)
            #expect(abs(rect.height - safeTop) <= pixel / 2, "\(mode)")
            #expect(abs(rect.maxY - screen.frame.maxY) <= pixel / 2 && abs(rect.minY - notch.minY) <= pixel / 2, "\(mode)")
            #expect(abs(geometry.morphState(for: mode).height - safeTop) <= pixel / 2, "\(mode)")
        }
        #expect(abs(geometry.morphState(for: .closed).neckHeight - safeTop) <= pixel / 2)
        #expect(abs(geometry.morphState(for: .expanded(height: 160)).neckHeight - safeTop) <= pixel / 2)
    }

    /// The card's neck is the notch's height on a notched display, even when the menu bar band is
    /// taller than the cutout (never `max(band, notch)`): the card's top, its content inset, its
    /// neck in the band and the morph's neck all stop at the notch's bottom edge.
    @MainActor @Test(arguments: [0, 1, 2, 6] as [CGFloat])
    func theCardsNeckIsTheNotchHeightWhateverTheBand(extra: CGFloat) throws {
        let screen = notchedScreen(width: 1512, height: 982, notchMinX: 663, notchWidth: 186, safeTop: 32, band: 32 + extra)
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        #expect(geometry.bandHeight == 32 + extra)
        #expect(geometry.neckHeight == notch.height && notch.height == 32)
        #expect(geometry.expandedTopInset == notch.height)
        // A card whose band part keeps to a narrow neck (an indicator near): the neck is notch tall.
        let mode = IslandMode.expanded(height: 160, side: 110, neck: 20)
        let spec = geometry.shape(for: mode)
        let neck = try #require(spec.neck)
        #expect(neck.height == notch.height)
        #expect(geometry.morphState(for: mode).neckHeight == notch.height)
        #expect(geometry.morphState(for: .expanded(height: 160)).neckHeight == notch.height)
        // The hit area of the neck's column runs to the band's bottom (B6, below).
        let rects = geometry.visibleRects(for: mode)
        #expect(rects.count == 2 && rects[0].maxY == notch.maxY && rects[0].minY == geometry.bandBottom)
    }

    /// Without a notch the card keeps the menu bar band (the pill's own inset is 0).
    @MainActor @Test(arguments: [22, 25, 30] as [CGFloat])
    func withoutANotchTheNeckIsTheMenuBarBand(band: CGFloat) {
        let geometry = IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), band: band))
        #expect(geometry.notch == nil)
        #expect(geometry.neckHeight == geometry.bandHeight && geometry.bandHeight == band)
        #expect(geometry.expandedTopInset == 0)
    }

    /// B6 with a band taller than the notch: the card's neck is the notch's height, so its body is
    /// drawn from the notch's bottom, 1 pt or more inside the menu bar. That sliver beside the neck
    /// beside the neck never takes the pointer or a click (the menu bar's); the body takes them only
    /// below the band, and the neck's column reaches down to it, so the two still meet.
    @MainActor @Test(arguments: [1, 2] as [CGFloat])
    func theBodysSliverInTheMenuBarNeverTakesClicks(extra: CGFloat) throws {
        let screen = notchedScreen(width: 1512, height: 982, notchMinX: 663, notchWidth: 186, safeTop: 32, band: 32 + extra)
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        let mode = IslandMode.expanded(height: 160, side: 110, neck: 20)
        let whole = geometry.rect(for: mode)
        let sliverY = (notch.minY + geometry.bandBottom) / 2           // inside the band, below the notch
        let beside = whole.minX + 4                                     // the body's left, outside the neck
        #expect(!geometry.acceptsMouse(CGPoint(x: beside, y: sliverY), mode: mode))
        #expect(geometry.acceptsMouse(CGPoint(x: beside, y: geometry.bandBottom - 0.5), mode: mode))
        #expect(geometry.acceptsMouse(CGPoint(x: notch.midX, y: sliverY), mode: mode))   // the neck's column
        let parts = geometry.visibleRects(for: mode)
        #expect(parts.count == 2 && parts[0].minY == geometry.bandBottom && parts[1].maxY == geometry.bandBottom)
        // The panel's own hover and hit rectangles (`IslandRootView`) follow the same rule.
        let spec = geometry.shape(for: mode)
        let root = IslandRootView(frame: CGRect(origin: .zero, size: spec.size))
        root.shapeSize = spec.size
        root.neck = spec.neck
        root.band = geometry.bandHeight
        let body = try #require(root.trackedRects.last)
        #expect(body.maxY == spec.size.height - geometry.bandHeight)
        #expect(root.trackedRects.first?.minY == body.maxY)                     // neck and body meet
        #expect(root.hitTest(CGPoint(x: 4, y: spec.size.height - notch.height - extra / 2)) == nil)
        // Band as tall as the notch: unchanged, the body starts right under the neck.
        root.band = notch.height
        #expect(root.trackedRects.last?.maxY == spec.size.height - notch.height)
    }
}

