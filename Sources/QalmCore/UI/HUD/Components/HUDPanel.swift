import SwiftUI

/// The 24 pt background grid (spec 5.5): `hairline` at the theme grid opacity, a static Canvas.
/// Draws nothing under Increase Contrast. Hidden from VoiceOver.
public struct HUDGridBackground: View {
    public static var opacity: Double { HUDMetrics.gridOpacity }
    @Environment(\.hudRendering) private var rendering

    public init() {}

    /// Grid line positions along one axis of length `length`.
    public static func lines(length: CGFloat) -> [CGFloat] {
        guard length > 0 else { return [] }
        return Array(stride(from: CGFloat(0), through: length, by: HUDMetrics.backgroundGrid))
    }

    public var body: some View {
        if rendering.showsGrid {
            Canvas { context, size in
                var path = Path()
                for x in Self.lines(length: size.width) {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in Self.lines(length: size.height) {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(HUDColor.hairline.opacity(Self.opacity)), lineWidth: HUDMetrics.hairline)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The root of every panel (spec 5.6). The window already draws blur and border (FloatingPanel
/// with HUD chrome), so this draws the optional grid, the header strip, the content, the footer
/// status line and the corner brackets on top.
///
///     HUDPanel(title: "Telemetry", stateChip: .system(.normal), captions: ["14:02:11"],
///              status: HUDStatusLine(context: "SRC IOKit · 1.0 Hz"), showsGrid: true) { ... }
public struct HUDPanel<Content: View>: View {
    public var title: String?
    public var stateChip: HUDStateChip?
    public var captions: [String]
    public var status: HUDStatusLine?
    public var showsGrid: Bool
    private let content: Content

    public init(title: String? = nil, stateChip: HUDStateChip? = nil, captions: [String] = [],
                status: HUDStatusLine? = nil, showsGrid: Bool = false,
                @ViewBuilder content: () -> Content) {
        self.title = title
        self.stateChip = stateChip
        self.captions = captions
        self.status = status
        self.showsGrid = showsGrid
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let title {
                HUDHeader(title: title, stateChip: stateChip, captions: captions)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let status {
                status
            }
        }
        .background { if showsGrid { HUDGridBackground() } }
        .overlay { HUDCornerBrackets() }
    }
}
