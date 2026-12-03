import AppKit
import SwiftUI
import Testing
@testable import QalmCore

/// Smoke and census tests for `QGlass`, `QGlassBand` and `QPanelFrame` (UI-PRD 4.1, 3.5; rev 2.1
/// N1 and N4). Lays views out in an offscreen `NSHostingView`; no PNG is written.
@MainActor
@Suite struct KitContainerTests {
    final class CensusBox: @unchecked Sendable { var entries: [QGlassCensusEntry] = [] }

    /// Lays `view` out at `size` and returns the hosting view and the census it reported.
    func layout<V: View>(_ view: V, size: CGSize = CGSize(width: 480, height: 320),
                         theme: ResolvedTheme = ResolvedTheme(theme: ThemeRegistry.ion, scheme: .dark))
        -> (NSHostingView<AnyView>, [QGlassCensusEntry]) {
        let box = CensusBox()
        let root = AnyView(view.qTheme(theme).onPreferenceChange(QGlassCensus.self) { value in
            MainActor.assumeIsolated { box.entries = value }
        })
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        return (host, box.entries)
    }

    func banded(glass: QFrameGlass = .hosted) -> some View {
        QPanelFrame("Clipboard", glass: glass) {
            QGlass(.capsule) { Text("Search").padding(8) }
        } content: {
            Text("Body")
        } footer: {
            QGlass(.capsule, interactive: true) { Text("Paste").padding(8) }
            QGlass(.capsule) { Text("Pin").padding(8) }
        }
    }

    @Test func bandedFrameLaysOutAndComplies() {
        for scheme in QScheme.allCases {
            for rendering in [QRendering.standard, QRendering(reduceTransparency: true), QRendering(increaseContrast: true)] {
                let theme = ResolvedTheme(theme: ThemeRegistry.ion, scheme: scheme, rendering: rendering)
                let (host, census) = layout(banded(), theme: theme)
                #expect(host.fittingSize.width > 0 && host.fittingSize.height > 0)
                #expect(QGlassCensus.violations(census).isEmpty, "\(scheme) \(rendering): \(QGlassCensus.violations(census))")
                #expect(census.filter { $0.kind == .frame }.count == 1)
                #expect(census.filter { $0.kind == .frame }.first?.source == .appKit)
                #expect(census.filter { $0.kind == .container }.count == 2)
                let shapes = census.filter { $0.kind == .shape }
                #expect(shapes.count == 3 && shapes.allSatisfy { $0.depth == 1 && $0.parent == .band })
                #expect(Set(shapes.compactMap(\.container)) == ["header", "footer"])
            }
        }
    }

    @Test func drawnFrameRegistersASwiftUIFrame() {
        let (_, census) = layout(banded(glass: .drawn))
        #expect(QGlassCensus.violations(census).isEmpty, "\(QGlassCensus.violations(census))")
        #expect(census.first { $0.kind == .frame }?.source == .swiftUI)
        #expect(census.first { $0.kind == .frame }?.depth == 0)
    }

    @Test func variantsLayOut() {
        let modules = QPanelFrame("Quick controls") { Text("Plates") } footer: { Text("Hints") }
        let body = QPanelFrame("Notice") { Text("Only body") }
        let bare = QPanelFrame("Lens", variant: .bare) { Circle() }
        let views: [AnyView] = [AnyView(modules), AnyView(body), AnyView(bare)]
        for v in views {
            let (host, census) = layout(v, size: CGSize(width: 340, height: 200))
            #expect(host.fittingSize.height > 0)
            #expect(QGlassCensus.violations(census).isEmpty)
        }
        #expect(QPanelFrame("x", compact: true) { Text("y") }.compact)
    }

    @Test func glassOverBodyOrInsideGlassIsReported() {
        let overBody = QPanelFrame("Bad") {
            QGlass(.capsule) { Text("Not allowed on the body") }
        }
        let (_, c1) = layout(overBody)
        #expect(QGlassCensus.violations(c1).contains { $0.contains("glass over body") }, "\(c1)")

        let nested = QPanelFrame("Bad") {
            QGlass(.capsule) { QGlass(.circle) { Text("x") } }
        } content: { Text("Body") }
        let (_, c2) = layout(nested)
        #expect(QGlassCensus.violations(c2).contains { $0.contains("depth 2") }, "\(c2)")

        let plateGlass = QGlass(.capsule) { Text("x") }.qGlassParent(.plate)
        let (_, c3) = layout(plateGlass)
        #expect(QGlassCensus.violations(c3).contains { $0.contains("glass over plate") })
    }

    @Test func budgetLimits() {
        let shape = QGlassCensusEntry(kind: .shape, depth: 1, container: "footer", parent: .band)
        #expect(QGlassCensus.violations(Array(repeating: shape, count: 8)).isEmpty)
        #expect(!QGlassCensus.violations(Array(repeating: shape, count: 9)).isEmpty)
        let c = QGlassCensusEntry(kind: .container, depth: 1, container: "footer", parent: .band)
        #expect(QGlassCensus.violations([c, c]).contains { $0.contains("more than one container") })
        #expect(!QGlassCensus.violations([QGlassCensus.appKitFrame, QGlassCensus.appKitFrame]).isEmpty)
    }

    /// N4: AppKit glass frames register too, by walking the view tree.
    @Test func appKitGlassIsCounted() {
        let content = NSView()
        let frame = GlassBackground.make(containing: content)
        let entries = QGlassCensus.appKitEntries(in: frame)
        #expect(entries.count == 1 && entries[0].kind == .frame && entries[0].source == .appKit)
        #expect(QGlassCensus.violations(entries).isEmpty)
    }

    /// Review fix 5: AppKit containers get unique ids, and glass inside a container is a
    /// legitimate depth-1 control; glass straight inside glass is still reported.
    @Test func appKitContainersAreBandsWithUniqueIDs() {
        guard #available(macOS 26.0, *) else { return }
        let frame = NSGlassEffectView()
        let body = NSView()
        frame.contentView = body
        let header = NSGlassEffectContainerView(), footer = NSGlassEffectContainerView()
        body.addSubview(header)
        body.addSubview(footer)
        header.addSubview(NSGlassEffectView())
        footer.addSubview(NSGlassEffectView())
        footer.addSubview(NSGlassEffectView())
        let entries = QGlassCensus.appKitEntries(in: frame)
        let containers = entries.filter { $0.kind == .container }
        #expect(containers.count == 2 && Set(containers.compactMap(\.container)).count == 2)
        let shapes = entries.filter { $0.kind == .shape }
        #expect(shapes.count == 3 && shapes.allSatisfy { $0.depth == 1 && $0.parent == .band && $0.container != nil })
        #expect(QGlassCensus.violations(entries).isEmpty, "\(QGlassCensus.violations(entries))")

        let stray = NSGlassEffectView()
        body.addSubview(stray)
        let nested = QGlassCensus.appKitEntries(in: frame)
        #expect(QGlassCensus.violations(nested).contains { $0.contains("glass over glass") })
    }

    /// The renderer seam: an injected renderer is asked for every piece of glass.
    @Test func injectedRendererIsUsed() {
        final class Recorder: QGlassRenderer, @unchecked Sendable {
            var requests: [QGlassRequest] = []
            func background(for request: QGlassRequest) -> AnyView {
                requests.append(request)
                return AnyView(Color.gray)
            }
        }
        let recorder = Recorder()
        _ = layout(banded(glass: .drawn).environment(\.qGlassRenderer, recorder))
        #expect(recorder.requests.contains { $0.depth == 0 })
        #expect(recorder.requests.contains { $0.depth == 1 && $0.interactive })
    }

    @Test func surfaceVisibilityDefaultsOnAndCanBeTurnedOff() {
        var env = EnvironmentValues()
        #expect(env.qSurfaceVisible)
        env.qSurfaceVisible = false
        #expect(!env.qSurfaceVisible)
        #expect(env.qGlassRenderer == nil)
        #expect(env.qTheme == ResolvedTheme.standard)
    }
}
