import CoreGraphics
import Testing
@testable import QalmIsland

/// F2: on a notched display the menu bar is as tall as the notch (`safeAreaInsets.top`), so the
/// wings, the closed shape and the neck are all that height: no 1 or 2 pt step at any edge.
@Suite struct IslandMenuBarHeightTests {
    /// 14" and 16" MacBook Pros at their default and scaled resolutions: (screen, safeAreaInsets.top).
    nonisolated static let displays: [(IslandScreen, CGFloat)] = [
        (notchedScreen(width: 1512, height: 982, notchMinX: 663, notchWidth: 186, safeTop: 32, band: 32), 32),      // 14" default
        (notchedScreen(width: 1728, height: 1117, notchMinX: 771, notchWidth: 186, safeTop: 32, band: 32), 32),     // 16" default
        (notchedScreen(width: 1800, height: 1169, notchMinX: 790, notchWidth: 220, safeTop: 38, band: 38), 38),     // 14" More Space
        (notchedScreen(width: 2056, height: 1329, notchMinX: 902, notchWidth: 252, safeTop: 38, band: 38), 38),     // 16" More Space
        (notchedScreen(width: 1352, height: 878, notchMinX: 580, notchWidth: 170, safeTop: 28, band: 28), 28),      // 14" Larger Text
        (defaultBuiltIn, 32), (moreSpace, 37), (largerText, 28),
    ]

    @MainActor @Test(arguments: IslandMenuBarHeightTests.displays.indices)
    func wingsClosedAndNeckAreTheMenuBarHeight(index: Int) throws {
        let (screen, safeTop) = Self.displays[index]
        let geometry = IslandGeometry(screen: screen)
        let pixel = 1 / screen.scale
        #expect(abs(geometry.bandHeight - safeTop) <= pixel / 2)
        #expect(abs(geometry.neckHeight - safeTop) <= pixel / 2)
        let notch = try #require(geometry.core)
        #expect(abs(notch.height - safeTop) <= pixel / 2)
        for mode in [IslandMode.closed, .wings(wing: IslandConstants.minimumWing, strip: 0),
                     .wings(wing: IslandConstants.maximumWing, strip: 0)] {
            let rect = geometry.rect(for: mode)
            #expect(abs(rect.height - safeTop) <= pixel / 2, "\(mode)")
            #expect(abs(rect.maxY - screen.frame.maxY) <= pixel / 2 && abs(rect.minY - geometry.bandBottom) <= pixel / 2, "\(mode)")
            #expect(abs(geometry.morphState(for: mode).height - safeTop) <= pixel / 2, "\(mode)")
        }
        #expect(abs(geometry.morphState(for: .closed).neckHeight - safeTop) <= pixel / 2)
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
        let rects = geometry.visibleRects(for: mode)
        #expect(rects.count == 2 && rects[0].height == notch.height && rects[0].minY == notch.minY)
    }

    /// Without a notch the card keeps the menu bar band (the pill's own inset is 0).
    @MainActor @Test(arguments: [22, 25, 30] as [CGFloat])
    func withoutANotchTheNeckIsTheMenuBarBand(band: CGFloat) {
        let geometry = IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), band: band))
        #expect(geometry.notch == nil)
        #expect(geometry.neckHeight == geometry.bandHeight && geometry.bandHeight == band)
        #expect(geometry.expandedTopInset == 0)
    }
}
