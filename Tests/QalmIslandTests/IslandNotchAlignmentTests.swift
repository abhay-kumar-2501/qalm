import AppKit
import CoreGraphics
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// A notched display whose auxiliary areas are given exactly (fractional ends, any scale, the
/// notch anywhere on the screen), as `NSScreen` reports them.
func measuredScreen(width: CGFloat, height: CGFloat, leftEnd: CGFloat, rightStart: CGFloat, safeTop: CGFloat,
                    scale: CGFloat, origin: CGPoint = .zero, id: UInt32 = 1) -> IslandScreen {
    let frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
    let left = CGRect(x: 0, y: height - safeTop, width: leftEnd, height: safeTop)
    let right = CGRect(x: rightStart, y: height - safeTop, width: width - rightStart, height: safeTop)
    let notch = ScreenGeometry.notch(frame: frame, safeAreaTop: safeTop, leftArea: left, rightArea: right)
    return IslandScreen(id: id, frame: frame,
                        visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: width, height: height - safeTop - 1),
                        notch: notch, isBuiltIn: true, isMain: true, scale: scale)
}

/// `path` with its curves cut into short lines: `Path.contains` misjudges points inside a quad
/// curve's control triangle (seen on the bottom-left corner), so containment is tested on lines.
func flattened(_ path: Path, steps: Int = 32) -> Path {
    func point(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u: CGFloat = 1 - t
        let x: CGFloat = u * u * a.x + 2 * u * t * c.x + t * t * b.x
        let y: CGFloat = u * u * a.y + 2 * u * t * c.y + t * t * b.y
        return CGPoint(x: x, y: y)
    }
    var out = Path()
    var current = CGPoint.zero
    path.forEach { (element: Path.Element) in
        switch element {
        case .move(let to): out.move(to: to); current = to
        case .line(let to): out.addLine(to: to); current = to
        case .quadCurve(let to, let control):
            for i in 1...steps { out.addLine(to: point(current, control, to, CGFloat(i) / CGFloat(steps))) }
            current = to
        case .curve(let to, _, _): out.addLine(to: to); current = to
        case .closeSubpath: out.closeSubpath()
        }
    }
    return out
}

/// Notched displays at every scale, with fractional ends and the notch off center.
let hugScreens: [IslandScreen] = [
    defaultBuiltIn, moreSpace, largerText,
    measuredScreen(width: 1512, height: 982, leftEnd: 640.3, rightStart: 830.6, safeTop: 32.2, scale: 1),
    measuredScreen(width: 1512, height: 982, leftEnd: 640.3, rightStart: 830.6, safeTop: 32.2, scale: 3),
]
let morphScreens: [IslandScreen] = hugScreens + [
    measuredScreen(width: 2056, height: 1329, leftEnd: 700, rightStart: 905.5, safeTop: 38, scale: 2),   // far off center
]

/// B1 and A4: the Island's notch is the hardware cutout as each display reports it, on that
/// display's pixel grid, and every shape is mirrored about the cutout's own center.
@MainActor @Suite struct NotchMetricsTests {
    static func onGrid(_ value: CGFloat, _ scale: CGFloat) -> Bool { abs((value * scale).rounded() - value * scale) < 1e-6 }

    @Test(arguments: [1.0, 2.0, 3.0] as [CGFloat])
    func theCutoutComesFromTheAuxiliaryAreasOnThePixelGrid(scale: CGFloat) throws {
        // Fractional ends, as scaled modes report them; the notch is off the screen's center.
        let screen = measuredScreen(width: 1512, height: 982, leftEnd: 640.3, rightStart: 830.6, safeTop: 32.2, scale: scale)
        let metrics = screen.metrics
        #expect(!metrics.isVirtual && metrics.scale == scale)
        for edge in [metrics.rect.minX, metrics.rect.maxX, metrics.rect.height] {
            #expect(Self.onGrid(edge, scale), "\(edge) at \(scale)x")
        }
        #expect(metrics.rect.maxY == screen.frame.maxY)                                   // the top of the screen
        // Width = frame − left − right, center = left end + width / 2 (within one pixel), never midX.
        let width = screen.frame.width - 640.3 - (1512 - 830.6)
        // Exactly the pixels wholly inside the reported cutout.
        let snapped = ((830.6 * scale).rounded(.down) - (640.3 * scale).rounded(.up)) / scale
        // Snapped inward: inside the reported cutout, by less than a pixel at each end.
        #expect(metrics.rect.minX >= 640.3 && metrics.rect.minX - 640.3 < 1 / scale)
        #expect(metrics.rect.maxX <= 830.6 && 830.6 - metrics.rect.maxX < 1 / scale)
        #expect(metrics.rect.height <= 32.2 && 32.2 - metrics.rect.height < 1 / scale)
        #expect(abs(metrics.rect.width - snapped) < 1e-9 && width - metrics.rect.width < 2 / scale)
        #expect(abs(metrics.centerX - (640.3 + width / 2)) < 1 / scale)
        #expect(abs(metrics.centerX - screen.frame.midX) > 10)
        #expect(Self.onGrid(metrics.bottomRadius, scale))
        let geometry = IslandGeometry(screen: screen)
        #expect(geometry.notch == metrics.rect && geometry.scale == scale)
    }

    @Test func theRadiusFollowsTheCutoutsHeightInEveryScaledMode() {
        #expect(NotchMetrics.bottomRadius(height: 32, scale: 2) == 10)                        // the default mode
        for (screen, height) in [(defaultBuiltIn, 32.0), (moreSpace, 37.0), (largerText, 28.0)] as [(IslandScreen, CGFloat)] {
            let metrics = screen.metrics
            #expect(metrics.rect.height == height)
            #expect(metrics.bottomRadius == NotchMetrics.bottomRadius(height: height, scale: 2))
            #expect(abs(metrics.bottomRadius / height - IslandConstants.notchRadiusRatio) <= 0.5 / height)
        }
    }

    @Test func aDisplayWithoutANotchGetsAVirtualOneOnItsCenter() {
        let screen = plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080))
        let metrics = screen.metrics
        #expect(metrics.isVirtual && metrics.rect.width == 0 && metrics.centerX == screen.frame.midX)
        #expect(metrics.rect.height == 25 && metrics.rect.maxY == screen.frame.maxY)    // menu-bar tall
        let geometry = IslandGeometry(screen: screen)
        #expect(geometry.notch == nil && geometry.usesPill)
        // The pill keeps its place under the bar, centered.
        #expect(abs((geometry.pill?.midX ?? 0) - screen.frame.midX) < 1e-6)
    }

    /// Two displays, two scales, two notch positions: each Island follows its own cutout.
    @Test func eachDisplayUsesItsOwnMetrics() {
        let h = IslandHarness(autoBezel: true)
        h.settings.set(.islandDisplay, .all)
        let a = measuredScreen(width: 1512, height: 982, leftEnd: 655.5, rightStart: 856.5, safeTop: 32, scale: 2, id: 1)
        let b = measuredScreen(width: 1280, height: 800, leftEnd: 500.25, rightStart: 680.75, safeTop: 37, scale: 1,
                               origin: CGPoint(x: 1512, y: 0), id: 2)
        h.system.screens = [a, b]
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandSymmetryPropertyTests.kinds[0])
        #expect(h.surfaces.live.count == 2)
        for surface in h.surfaces.live {
            let screen = surface.display.screen
            let geometry = surface.display.geometry
            #expect(geometry.notch == screen.metrics.rect && geometry.scale == screen.scale)
            let rect = geometry.rect(for: surface.display.mode)
            let center = screen.metrics.centerX
            #expect(abs((center - rect.minX) - (rect.maxX - center)) < 1e-6, "\(screen.id)")
            #expect(NotchMetricsTests.onGrid(rect.minX, screen.scale) && NotchMetricsTests.onGrid(rect.maxX, screen.scale))
        }
        controller.stop()
    }
}

/// B1: the closed shape is the cutout itself (full width, the hardware's corners), and the bottom
/// corners along the bezel follow its radius.
@MainActor @Suite struct NotchHugTests {
    @Test(arguments: hugScreens)
    func theClosedShapeIsExactlyTheCutout(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        #expect(geometry.rect(for: .closed) == notch)
        let spec = geometry.shape(for: .closed)
        #expect(spec.topRadius == 0 && spec.bottomRadius == geometry.notchRadius && spec.neck == nil)
        let path = flattened(IslandShape(spec: spec).path(in: CGRect(origin: .zero, size: spec.size)))
        let w = spec.size.width, h = spec.size.height, r = spec.bottomRadius
        // Flush with the cutout's top edge and both outer edges, all the way down to the corners.
        for x in stride(from: 0.25, to: w, by: 1) { #expect(path.contains(CGPoint(x: x, y: 0.25))) }
        for y in stride(from: 0.25, to: h - r, by: 1) {
            #expect(path.contains(CGPoint(x: 0.25, y: y)) && path.contains(CGPoint(x: w - 0.25, y: y)), "y \(y)")
        }
        // The hardware's rounded bottom corners: the very corner is outside, the bottom edge inside.
        #expect(!path.contains(CGPoint(x: 0.5, y: h - 0.5)) && !path.contains(CGPoint(x: w - 0.5, y: h - 0.5)))
        #expect(path.contains(CGPoint(x: r + 0.5, y: h - 0.5)) && path.contains(CGPoint(x: w - r - 0.5, y: h - 0.5)))
    }

    @Test(arguments: hugScreens)
    func bezelCornersFollowTheCutoutsRadius(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        let flat = geometry.shape(for: .wings(wing: 70, strip: 0))
        #expect(flat.bottomRadius == geometry.notchRadius)                               // the same corner as the cutout
        let strip = geometry.shape(for: .wings(wing: 70, strip: IslandConstants.barStrip))
        #expect(strip.bottomRadius == geometry.aligned(geometry.notchRadius + IslandConstants.barStrip))
        let bar = IslandBezel(side: 120, height: notch.height + IslandConstants.bezelExtraHeight)
        #expect(geometry.shape(for: .bezel(bar)).bottomRadius
                == geometry.aligned(geometry.notchRadius + IslandConstants.bezelExtraHeight))
        // The card keeps its own radius.
        #expect(geometry.shape(for: .expanded(height: 160)).bottomRadius == IslandConstants.openBottomRadius)
    }
}

/// A1–A3, B3 in every frame: the shape and its content sampled across every morph (expand,
/// retract, form to form, the shrink when something must not be covered), at progress 0, 0.1 …
/// 1 and a spring overshoot. SwiftUI animates `IslandShape.animatableData` and the frame from one
/// shared spring progress, so a frame is the linear mix of the two ends at that progress.
@MainActor @Suite struct IslandMorphFrameTests {
    static let progress: [CGFloat] = Array(stride(from: 0, through: 1.0001, by: 0.1)) + [1.08]

    static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    /// The neck mid-morph, as `IslandShape` animates it (minX, width and height are each mixed; a
    /// form without a neck is one as wide and tall as itself). Nil when neither form has one.
    static func mixNeck(_ a: IslandShapeSpec, _ b: IslandShapeSpec, _ t: CGFloat) -> CGRect? {
        guard a.neck != nil || b.neck != nil else { return nil }
        let na = a.neck ?? CGRect(origin: .zero, size: a.size), nb = b.neck ?? CGRect(origin: .zero, size: b.size)
        return CGRect(x: mix(na.minX, nb.minX, t), y: 0, width: mix(na.width, nb.width, t), height: mix(na.height, nb.height, t))
    }

    /// The frame at progress `t` of a morph from `a` to `b`: the shape's spec and its global rect.
    static func frame(_ geometry: IslandGeometry, from a: IslandMode, to b: IslandMode,
                      at t: CGFloat) -> (spec: IslandShapeSpec, rect: CGRect) {
        let sa = geometry.shape(for: a), sb = geometry.shape(for: b)
        let ra = geometry.rect(for: a), rb = geometry.rect(for: b)
        var spec = sb
        spec.size = CGSize(width: mix(sa.size.width, sb.size.width, t), height: mix(sa.size.height, sb.size.height, t))
        spec.topRadius = mix(sa.topRadius, sb.topRadius, t)
        spec.bottomRadius = mix(sa.bottomRadius, sb.bottomRadius, t)
        spec.neck = mixNeck(sa, sb, t)
        let rect = CGRect(x: mix(ra.minX, rb.minX, t), y: mix(ra.minY, rb.minY, t),
                          width: mix(ra.width, rb.width, t), height: mix(ra.height, rb.height, t))
        return (spec, rect)
    }

    static func forms(_ geometry: IslandGeometry) -> [IslandMode] {
        guard let notch = geometry.notch else { return [] }
        let face = IslandWingContent(left: 18, right: 40, compactRight: 30, bar: false)
        return [
            .closed,
            IslandPlanner.liveWings(face, leftSpan: nil, rightSpan: nil),                                 // compact wings
            IslandPlanner.liveWings(face, leftSpan: 70, rightSpan: nil),                                  // shrunk by the menus
            .wings(IslandWings(left: IslandPlanner.liveWingMinimum, right: IslandPlanner.liveWingMinimum, strip: 0)),
            .wings(wing: 60, strip: IslandConstants.barStrip),                            // live levels
            .below(ear: IslandConstants.peekTopRadius),
            .bezel(IslandPlanner.bezel(notch: notch, frame: geometry.frame, leftSpan: nil, rightSpan: nil)),   // event bar
            .bezel(IslandPlanner.bezel(notch: notch, frame: geometry.frame, leftSpan: 400, rightSpan: 90)),    // hover bar
            .expanded(height: 160, side: 180),               // the card
            .expanded(height: IslandConstants.expandedMaxHeight),
            .expanded(height: 160, side: 120, neck: 40),                                  // the card shrunk around an indicator
        ]
    }

    @Test(arguments: morphScreens)
    func everyFrameOfEveryMorphIsMirrorSymmetricAboutTheCutout(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        let forms = Self.forms(geometry)
        var checked = 0
        for a in forms {
            for b in forms where a != b {
                for t in Self.progress {
                    let (spec, rect) = Self.frame(geometry, from: a, to: b, at: t)
                    let label = "\(a) → \(b) at \(t)"
                    // The frame: centered on the cutout's center, top on the top of the screen.
                    #expect(abs((notch.midX - rect.minX) - (rect.maxX - notch.midX)) < 1e-6, "\(label)")
                    #expect(abs(rect.maxY - screen.frame.maxY) < 1e-6, "\(label)")
                    // The outline: each row's extent is mirrored about the center.
                    let path = flattened(IslandShape(spec: spec).path(in: CGRect(origin: .zero, size: spec.size)))
                    let mid = spec.size.width / 2
                    // Rows off the half-point grid: a scan line through a vertex of the cut-up
                    // outline can be misjudged by `contains`.
                    for y in stride(from: CGFloat(0.4137), to: spec.size.height, by: 2) {
                        guard let (left, right) = Self.extent(path, y: y, width: spec.size.width) else { continue }
                        // Each edge is found to 1/64 pt: mirrored to within that resolution.
                        #expect(abs((mid - left) - (right - mid)) <= 1.0 / 32, "\(label) row \(y): \(left)…\(right)")
                    }
                    // The content's mask: its hole is exactly the cutout, in every frame.
                    let hole = IslandNotchCutout.hole(in: spec.size, notch: notch.size)
                    #expect(abs(rect.minX + hole.minX - notch.minX) < 1e-6 && hole.size == notch.size, "\(label)")
                    let mask = IslandNotchCutout(notch: notch.size).path(in: CGRect(origin: .zero, size: spec.size))
                    for p in Self.samples(in: hole.intersection(CGRect(origin: .zero, size: spec.size))) { #expect(!mask.contains(p, eoFill: true), "\(label): \(p) drawable") }
                    checked += 1
                }
            }
        }
        #expect(checked == forms.count * (forms.count - 1) * Self.progress.count)
    }

    /// The wings' content regions: beside the cutout, mirror images of each other, in every frame
    /// of every morph into, out of and between wings (the content keeps its end layout and is
    /// centered in the animating frame, as SwiftUI lays it out).
    @Test(arguments: morphScreens)
    func wingContentIsNeverUnderTheCutoutInAnyFrame(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        let forms = Self.forms(geometry)
        for case .wings(let wings) in forms {
            let end = geometry.shape(for: .wings(wings)).size
            let regions = IslandWingsContent.regions(wings: wings, notch: notch.size)
            #expect(abs((end.width / 2 - regions.left.midX) - (regions.right.midX - end.width / 2)) < 1e-6)
            #expect(regions.left.width == regions.right.width)
            for other in forms where other != .wings(wings) {
                for t in Self.progress {
                    for (from, to, p) in [(other, IslandMode.wings(wings), t), (.wings(wings), other, 1 - t)] {
                        let size = Self.frame(geometry, from: from, to: to, at: p).spec.size
                        let shift = (size.width - end.width) / 2
                        let hole = IslandNotchCutout.hole(in: size, notch: notch.size)
                        for region in [regions.left, regions.right] where region.width > 0 {
                            let placed = region.offsetBy(dx: shift, dy: 0)
                            let overlap = placed.intersection(hole)
                            #expect(overlap.isNull || overlap.width < 1e-6, "\(from) → \(to) at \(p): \(placed) vs \(hole)")
                        }
                    }
                }
            }
        }
    }

    /// Where row `y` of `path` starts and ends, to 1/64 pt: every row of the outline is one span
    /// through the center, so each edge is found by bisection from the center outward.
    static func extent(_ path: Path, y: CGFloat, width: CGFloat) -> (CGFloat, CGFloat)? {
        let mid = width / 2
        guard path.contains(CGPoint(x: mid, y: y)) else { return nil }
        func edge(outside: CGFloat) -> CGFloat {
            var inside = mid, outside = outside
            while abs(outside - inside) > 1.0 / 64 {
                let x = (inside + outside) / 2
                if path.contains(CGPoint(x: x, y: y)) { inside = x } else { outside = x }
            }
            return (inside + outside) / 2
        }
        return (edge(outside: -1), edge(outside: width + 1))
    }

    static func samples(in rect: CGRect) -> [CGPoint] {
        guard rect.width > 1, rect.height > 1 else { return [] }
        return stride(from: rect.minX + 0.5, to: rect.maxX, by: max(1, rect.width / 12)).flatMap { x in
            stride(from: rect.minY + 0.5, to: rect.maxY, by: max(1, rect.height / 6)).map { CGPoint(x: x, y: $0) }
        }
    }
}

/// B3 rendered: the real Island view draws no content pixel under the cutout, at rest and in a
/// frame mid-morph, and the mask it uses is the cutout exactly.
@MainActor @Suite struct IslandNotchClipRenderTests {
    @Test func theMaskRemovesExactlyTheCutout() throws {
        let size = CGSize(width: 300, height: 40), notch = CGSize(width: 180, height: 32)
        let view = Color.white.frame(width: size.width, height: size.height).islandNotchClip(notch)
        let pixel = try Self.render(view, size: size)
        let hole = IslandNotchCutout.hole(in: size, notch: notch)
        for y in 0..<Int(size.height) {
            for x in stride(from: 0, to: Int(size.width), by: 3) {
                let inside = hole.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5))
                #expect(pixel(x, y).a == (inside ? 0 : 255), "(\(x), \(y))")
            }
        }
    }

    /// A display without a notch (the pill): no mask at all, every pixel is drawn.
    @Test(arguments: [nil, CGSize.zero] as [CGSize?])
    func withoutANotchNothingIsMasked(notch: CGSize?) throws {
        let size = CGSize(width: 120, height: 30)
        let pixel = try Self.render(Color.white.frame(width: size.width, height: size.height).islandNotchClip(notch), size: size)
        for y in 0..<Int(size.height) {
            for x in 0..<Int(size.width) { #expect(pixel(x, y).a == 255, "(\(x), \(y))") }
        }
    }

    @Test(arguments: [0.3, 0.6, 1.0] as [CGFloat])
    func noContentPixelIsUnderTheCutout(progress: CGFloat) throws {
        let screen = defaultBuiltIn
        let content = IslandContentModel()
        var arbiter = IslandArbiter()
        arbiter.post(Activity(id: "privacy.call", kind: .privacy, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "video.fill"),
                              readout: .text("12:34:56"), title: "FaceTime"), now: t0)
        content.presentation = arbiter.presentation()
        let face = try #require(content.collapsedFace)
        let mode = IslandPlanner.collapsedMode(IslandText.wingContent(face), leftSpan: 300, rightSpan: 300)
        guard case .wings = mode else { Issue.record("no wings: \(mode)"); return }
        let display = IslandDisplayModel(content: content, screen: screen)
        display.mode = mode
        let geometry = display.geometry
        let notch = try #require(geometry.notch)
        // A frame of the expand from the closed notch: the content at its end layout, the shape partway.
        let spec = IslandMorphFrameTests.frame(geometry, from: .closed, to: mode, at: progress).spec
        let stage = IslandStage(mode: mode, shape: spec, shown: true)
        let size = CGSize(width: spec.size.width.rounded(.up), height: spec.size.height.rounded(.up))
        let view = IslandView(display: display, stage: stage).frame(width: size.width, height: size.height, alignment: .top)
        let pixel = try Self.render(view, size: size)
        let hole = IslandNotchCutout.hole(in: spec.size, notch: notch.size).insetBy(dx: 1, dy: 1)
        var lit: [CGPoint] = []
        var litOutside = 0
        for y in 0..<Int(size.height) {
            for x in 0..<Int(size.width) {
                let p = pixel(x, y)
                let bright = max(p.r, p.g, p.b) > 24
                if hole.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) {
                    if bright { lit.append(CGPoint(x: x, y: y)) }
                } else if bright {
                    litOutside += 1
                }
            }
        }
        #expect(lit.isEmpty, "content under the cutout at \(lit.prefix(5))")
        if progress == 1 { #expect(litOutside > 20, "the wings drew nothing (vacuous)") }
    }

    /// The mask is what keeps the cutout clear, not the layout: a bar whose side pieces are wider
    /// than their (tiny) side, so they spill into the cutout, renders nothing there through the
    /// real `IslandView`. The same content without the mask is checked to light the cutout, so the
    /// test cannot pass vacuously (deleting `.islandNotchClip` from `IslandView` fails it).
    @Test(arguments: [4, 12] as [CGFloat])
    func contentThatSpillsIntoTheCutoutIsMaskedByTheView(side: CGFloat) throws {
        let screen = defaultBuiltIn
        let content = IslandContentModel()
        var arbiter = IslandArbiter()
        arbiter.post(Activity(id: "privacy.call", kind: .privacy, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "video.fill"),
                              readout: .text("12:34:56"), title: "FaceTime"), now: t0)
        content.presentation = arbiter.presentation()
        let display = IslandDisplayModel(content: content, screen: screen)
        let geometry = display.geometry
        let notch = try #require(geometry.notch)
        let bezel = IslandBezel(side: side, height: notch.height)
        let mode = IslandMode.bezel(bezel)
        display.mode = mode
        let spec = geometry.shape(for: mode)
        let size = CGSize(width: spec.size.width.rounded(.up), height: spec.size.height.rounded(.up))
        let hole = IslandNotchCutout.hole(in: spec.size, notch: notch.size).insetBy(dx: 1, dy: 1)

        func lit(_ pixel: (Int, Int) -> RGBA) -> Int {
            var count = 0
            for y in 0..<Int(size.height) {
                for x in 0..<Int(size.width)
                where hole.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) && max(pixel(x, y).r, pixel(x, y).g, pixel(x, y).b) > 24 {
                    count += 1
                }
            }
            return count
        }
        // The bar's content alone, as laid out: its pieces reach into the cutout.
        let bare = IslandBezelContent(face: content.bezelFace, line: content.bezelLine, bezel: bezel, notchWidth: notch.width,
                                      action: nil, meter: nil, glyphs: nil, onOpenDetails: nil)
            .frame(width: spec.size.width, height: spec.size.height, alignment: .top)
        let bareLit = lit(try Self.render(bare, size: size))
        #expect(bareLit > 0, "the content does not reach the cutout (vacuous)")
        // The real view: the same content, masked.
        let stage = IslandStage(mode: mode, shape: spec, shown: true)
        let view = IslandView(display: display, stage: stage).frame(width: size.width, height: size.height, alignment: .top)
        let maskedLit = lit(try Self.render(view, size: size))
        #expect(maskedLit == 0, "content drawn under the cutout (\(maskedLit) lit; unmasked \(bareLit))")
    }

    struct RGBA { var r: UInt8, g: UInt8, b: UInt8, a: UInt8 }

    /// Renders `view` at 1x; the pixel at (x, y), y from the top.
    static func render(_ view: some View, size: CGSize) throws -> (Int, Int) -> RGBA {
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
        #expect(drawn && width == Int(size.width) && height == Int(size.height))
        return { x, y in
            guard x >= 0, y >= 0, x < width, y < height else { return RGBA(r: 0, g: 0, b: 0, a: 0) }
            let i = (y * width + x) * 4
            return RGBA(r: pixels[i], g: pixels[i + 1], b: pixels[i + 2], a: pixels[i + 3])
        }
    }
}

/// B3 for the live panel, which masks its content with the morph's Core Animation layer instead of
/// `.islandNotchClip` (`IslandView(drawsShape: false)`): the same two rules.
@MainActor @Suite struct IslandLiveNotchMaskTests {
    /// Without a notch: no hole at all, the mask is the outline alone (only the pill's own edge).
    @Test func withoutANotchTheLiveMaskHasNoHole() {
        let geometry = IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true))
        #expect(geometry.notchMorphState == nil)
        for mode in [IslandMode.closed, .expanded(height: 160)] {
            let state = geometry.morphState(for: mode)
            #expect(IslandOutline.mask(state, concave: false, hole: geometry.notchMorphState) == IslandOutline.path(state, concave: false))
        }
        let driver = IslandMorphDriver(scheduler: ManualScheduler(), now: { 0 })
        let state = geometry.morphState(for: .expanded(height: 160))
        driver.jump(to: state, geometry: geometry)
        #expect(driver.layers.mask.path == IslandOutline.path(state, concave: false))
    }

    /// With a notch: every point of the cutout the hardware hides (`IslandNotchCutout`'s hole, as
    /// the still renders mask it, less the cutout's own rounded corners) is outside the live mask,
    /// at rest in every form, on every display.
    @Test(arguments: morphScreens)
    func theLiveMaskHidesTheCutoutInEveryForm(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        let hole = try #require(geometry.notchMorphState)
        let cutout = IslandOutline.path(hole, concave: true)
        for mode in IslandMorphFrameTests.forms(geometry) {
            let state = geometry.morphState(for: mode)
            let mask = IslandOutline.mask(state, concave: true, hole: hole)
            // The rectangle the still clip removes, in the outline's coordinates (origin top center).
            let rect = CGRect(x: -notch.width / 2, y: 0, width: notch.width, height: notch.height).insetBy(dx: 1, dy: 1)
            var checked = 0
            for x in stride(from: rect.minX + 0.37, to: rect.maxX, by: 4) {
                for y in stride(from: rect.minY + 0.41, to: rect.maxY, by: 3) where cutout.contains(CGPoint(x: x, y: y)) {
                    #expect(!mask.contains(CGPoint(x: x, y: y), using: .evenOdd), "\(mode): (\(x), \(y)) drawable")
                    checked += 1
                }
            }
            #expect(checked > 50, "\(mode): vacuous")
        }
    }
}
