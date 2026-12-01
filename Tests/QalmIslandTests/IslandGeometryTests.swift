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

/// Spec 6.6 items 1 and 2.
@Suite struct IslandGeometryTests {
    @Test func coreIsExactlyTheNotchRectangle() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let core = try #require(geometry.core)
        #expect(core == CGRect(x: 646, y: 924, width: 179, height: 32))
        #expect(geometry.bandBottom == 923)
        #expect(geometry.peek == CGRect(x: 646, y: 902, width: 179, height: 22))
        #expect(geometry.tray(height: 120) == CGRect(x: 545.5, y: 803, width: 380, height: 120))
        #expect(geometry.pill == nil)
    }

    /// For every point of a 1 pt grid across the menu bar band, `acceptsMouse` is true only inside
    /// the notch, in every state and with the smallest and largest tray.
    @Test(arguments: [defaultBuiltIn, moreSpace, largerText])
    func bandGridAcceptsOnlyInsideTheNotch(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.core)
        for state in IslandVisualState.allCases {
            for trayHeight in [IslandConstants.trayMinHeight, IslandConstants.trayMaxHeight] {
                var y = geometry.bandBottom
                while y <= geometry.frame.maxY {
                    var x = geometry.frame.minX
                    while x <= geometry.frame.maxX {
                        let point = CGPoint(x: x, y: y)
                        let accepts = geometry.acceptsMouse(point, state: state, trayHeight: trayHeight)
                        #expect(accepts == notch.contains(point), "\(state) at \(point)")
                        if accepts != notch.contains(point) { return }
                        x += 1
                    }
                    y += 1
                }
            }
        }
    }

    @Test(arguments: [defaultBuiltIn, moreSpace, largerText,
                      plainScreen(CGRect(x: -1920, y: 0, width: 1920, height: 1080)),
                      plainScreen(CGRect(x: 1470, y: -200, width: 2560, height: 1440)),
                      plainScreen(CGRect(x: -300, y: 956, width: 2560, height: 1440), band: 24)])
    func noInteractiveRectIntersectsTheBandOutsideTheNotch(screen: IslandScreen) {
        let geometry = IslandGeometry(screen: screen)
        for state in IslandVisualState.allCases {
            for pillVisible in [false, true] {
                for rect in geometry.interactiveRects(state: state, trayHeight: IslandConstants.trayMaxHeight,
                                                      pillVisible: pillVisible) {
                    let overlap = rect.intersection(geometry.band)
                    let inBand = !overlap.isNull && overlap.width > 0 && overlap.height > 0
                    if inBand {
                        #expect(geometry.core.map { $0.contains(overlap) } == true, "\(rect) in the band")
                    }
                    #expect(geometry.frame.contains(rect), "\(rect) off the display")
                }
            }
        }
    }

    @Test(arguments: [plainScreen(CGRect(x: -1920, y: 0, width: 1920, height: 1080)),
                      plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080)),
                      plainScreen(CGRect(x: 0, y: 956, width: 1920, height: 1080))])
    func externalDisplayGridNeverAcceptsInTheBand(screen: IslandScreen) {
        let geometry = IslandGeometry(screen: screen)
        #expect(geometry.usesPill)
        for state in IslandVisualState.allCases {
            var y = geometry.bandBottom
            while y <= geometry.frame.maxY {
                var x = geometry.frame.minX
                while x <= geometry.frame.maxX {
                    #expect(!geometry.acceptsMouse(CGPoint(x: x, y: y), state: state, pillVisible: true))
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
        // The tray hangs from the pill.
        #expect(geometry.tray(height: 100).maxY == pill.minY)
        // Hidden while idle: nothing accepts the mouse.
        #expect(geometry.interactiveRects(state: .idle, trayHeight: 100, pillVisible: false).isEmpty)
        #expect(geometry.acceptsMouse(CGPoint(x: pill.midX, y: pill.midY), state: .live, pillVisible: true))
    }

    @Test func autoHiddenMenuBarUsesTheNotchHeight() {
        var screen = defaultBuiltIn
        screen.visibleFrame = screen.frame
        let geometry = IslandGeometry(screen: screen)
        #expect(geometry.bandBottom == 924)
        #expect(geometry.tray(height: 100).maxY == 924)
        var plain = plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        plain.visibleFrame = plain.frame
        #expect(IslandGeometry(screen: plain).bandHeight == IslandConstants.fallbackBandHeight)
    }

    @Test func wingsWindowCoversWidestWingsAndPeek() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let window = try #require(geometry.wingsWindowFrame)
        let widest = try #require(geometry.wingSpan(left: IslandConstants.activityWingWantedMax,
                                                    right: IslandConstants.activityWingWantedMax))
        #expect(window.contains(widest))
        #expect(window.contains(try #require(geometry.peek)))
        #expect(window.maxY == 956)
    }

    @Test func localCoordinatesFlipToTopLeft() {
        let window = CGRect(x: 100, y: 200, width: 300, height: 50)
        #expect(IslandGeometry.local(CGRect(x: 110, y: 240, width: 20, height: 10), in: window)
                == CGRect(x: 10, y: 0, width: 20, height: 10))
    }

    @Test func traySizeStaysWithinBounds() {
        let smallest = IslandTrayLayout.make(detailLines: 0, hasOthers: false, hasActions: false)
        let largest = IslandTrayLayout.make(detailLines: 5, hasOthers: true, hasActions: true)
        #expect(smallest.height >= IslandConstants.trayMinHeight)
        #expect(largest.height <= IslandConstants.trayMaxHeight)
        #expect(largest.detailLines == 2)
        #expect(largest.showsOthers)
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
