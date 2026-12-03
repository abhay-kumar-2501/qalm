import SwiftUI

/// `QPanelFrame` layouts.
public enum QPanelVariant: Sendable, Equatable {
    /// Header band, body, footer band.
    case banded
    /// No header: plates on a full-height body; optional footer band.
    case modules
    /// Frame only: the content fills the glass.
    case bare
}

/// Who draws a `QPanelFrame`'s depth-0 glass.
public enum QFrameGlass: Sendable, Equatable {
    /// The hosting window draws the glass (FloatingPanel / GlassBackground); the frame registers
    /// it in the census with `.qGlassHostedFrame()`.
    case hosted
    /// Drawn here with `QGlass(role: .frame)`.
    case drawn
}

/// The one chrome for every floating panel (UI-PRD 4.1): glass slab, clear bands, smoked body.
///
/// Anatomy: frame glass (depth 0, radius `frame` or `frameCompact`) > header band (clear, 52 high;
/// the command bar passes 72) > body (the `body` scrim, edge to edge between the bands, 12 pt
/// padding) > footer band (clear, 44 high). A `hairline` separates each band from the body.
///
/// ```swift
/// QPanelFrame("Clipboard") {
///     QGlass(.capsule) { TextField("Search", text: $query).padding(8) }
/// } content: {
///     ClipList(...)
/// } footer: {
///     QGlass(.capsule) { Text("Paste").padding(8) }
/// }
/// ```
/// Each band's content is wrapped in its own `QGlassBand`, so glass controls placed directly in
/// a band satisfy the depth rule. The frame glass is AppKit by default (`.hosted`: the window's
/// `GlassBackground` draws it and the frame registers it in the census); `.drawn` draws it in
/// SwiftUI with `QGlass(role: .frame)` (standalone hosts and the render kit).
public struct QPanelFrame<Header: View, Content: View, Footer: View>: View {
    public typealias Variant = QPanelVariant
    public typealias FrameGlass = QFrameGlass

    public var title: String
    public var variant: Variant
    public var compact: Bool
    public var headerHeight: CGFloat
    public var bodyPadding: CGFloat
    public var glass: FrameGlass
    private let header: Header
    private let content: Content
    private let footer: Footer

    @Environment(\.qTheme) private var theme

    /// - Parameters:
    ///   - title: the surface name; the frame is an accessibility group with this label.
    ///   - compact: panels 360 pt wide or narrower use `frameCompact` (20).
    ///   - headerHeight: 52 by default; the command bar passes `QSpace.commandBarHeader`.
    ///   - bodyPadding: 12 by default; lists pass `QSpace.listPadding`.
    public init(_ title: String, variant: Variant = .banded, compact: Bool = false,
                headerHeight: CGFloat = QSpace.headerBand, bodyPadding: CGFloat = QSpace.bodyPadding,
                glass: FrameGlass = .hosted,
                @ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content,
                @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.variant = variant
        self.compact = compact
        self.headerHeight = headerHeight
        self.bodyPadding = bodyPadding
        self.glass = glass
        self.header = header()
        self.content = content()
        self.footer = footer()
    }

    public var radius: CGFloat { CGFloat(compact ? theme.shape.frameCompact : theme.shape.frame) }

    private var hasHeader: Bool { variant == .banded && Header.self != EmptyView.self }
    private var hasFooter: Bool { variant != .bare && Footer.self != EmptyView.self }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        framed(
            stack
                .background { if theme.rendering.opaque { theme.color(.base) } }
                .clipShape(shape)
                .overlay {
                    if theme.rendering.drawsLineEdges {
                        shape.strokeBorder(theme.color(.line), lineWidth: QStroke.hairline)
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var stack: some View {
        if variant == .bare {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                if hasHeader {
                    band("header", height: headerHeight) { header }
                    divider
                }
                content
                    .padding(bodyPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(theme.color(.body))
                    .qGlassParent(.body)
                if hasFooter {
                    divider
                    band("footer", height: CGFloat(theme.shape.footerBand)) { footer }
                }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(theme.color(.hairline)).frame(height: QStroke.hairline).accessibilityHidden(true)
    }

    private func band<B: View>(_ id: String, height: CGFloat, @ViewBuilder _ content: () -> B) -> some View {
        QGlassBand(id) {
            HStack(spacing: QSpace.s3) { content() }
                .padding(.horizontal, bodyPadding)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        }
        .qGlassParent(.band)
    }

    @ViewBuilder private func framed<V: View>(_ v: V) -> some View {
        switch glass {
        case .hosted:
            v.qGlassHostedFrame()
        case .drawn:
            QGlass(.roundedRect(cornerRadius: radius), role: .frame) { v }
        }
    }
}

public extension QPanelFrame where Footer == EmptyView {
    /// Header and body, no footer band.
    init(_ title: String, variant: Variant = .banded, compact: Bool = false,
         headerHeight: CGFloat = QSpace.headerBand, bodyPadding: CGFloat = QSpace.bodyPadding,
         glass: FrameGlass = .hosted,
         @ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
        self.init(title, variant: variant, compact: compact, headerHeight: headerHeight, bodyPadding: bodyPadding,
                  glass: glass, header: header, content: content, footer: { EmptyView() })
    }
}

public extension QPanelFrame where Header == EmptyView {
    /// No header band: `.modules` (plates on a full-height body, optional footer).
    init(_ title: String, variant: Variant = .modules, compact: Bool = false,
         bodyPadding: CGFloat = QSpace.bodyPadding, glass: FrameGlass = .hosted,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(title, variant: variant, compact: compact, bodyPadding: bodyPadding, glass: glass,
                  header: { EmptyView() }, content: content, footer: footer)
    }
}

public extension QPanelFrame where Header == EmptyView, Footer == EmptyView {
    /// Body only (`.modules`) or frame only (`.bare`).
    init(_ title: String, variant: Variant = .modules, compact: Bool = false,
         bodyPadding: CGFloat = QSpace.bodyPadding, glass: FrameGlass = .hosted,
         @ViewBuilder content: () -> Content) {
        self.init(title, variant: variant, compact: compact, bodyPadding: bodyPadding, glass: glass,
                  header: { EmptyView() }, content: content, footer: { EmptyView() })
    }
}
