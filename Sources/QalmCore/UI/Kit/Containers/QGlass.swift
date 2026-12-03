import AppKit
import SwiftUI

// QGlass: the kit's single entry point for Liquid Glass (UI-PRD 4.1, 3.5). Every piece of glass
// registers itself in the `QGlassCensus` preference so the glass depth rule is testable
// (B5, `GlassBudgetTests`), and draws through `\.qGlassRenderer` when one is injected.
//
// The depth rule: depth 0 is the frame; depth 1 is a glass control placed directly on a clear
// band, inside that band's single `QGlassBand` (a `GlassEffectContainer`). Nothing else.

/// What a piece of glass sits on.
public enum QGlassParent: String, Sendable, Equatable {
    /// Nothing: a top-level frame.
    case none
    /// A clear header or footer band (the only place for depth-1 glass).
    case band
    /// The smoked body, a plate, a well or a popover: glass is forbidden here.
    case body, plate, well, popover
    /// Another piece of glass (forbidden for controls inside depth-1 glass).
    case glass
}

/// The glass context a view sits in, set by `QGlass`, `QGlassBand`, `QPanelFrame` and
/// `.qGlassParent(_:)`.
public struct QGlassContext: Sendable, Equatable {
    public var parent: QGlassParent
    /// The `QGlassBand` id this view is inside, if any.
    public var container: String?
    /// The depth of the nearest enclosing glass, if any.
    public var glassDepth: Int?

    public init(parent: QGlassParent = .none, container: String? = nil, glassDepth: Int? = nil) {
        self.parent = parent
        self.container = container
        self.glassDepth = glassDepth
    }
}

private struct QGlassContextKey: EnvironmentKey {
    static let defaultValue = QGlassContext()
}

public extension EnvironmentValues {
    var qGlassContext: QGlassContext {
        get { self[QGlassContextKey.self] }
        set { self[QGlassContextKey.self] = newValue }
    }
}

// MARK: - Census

/// One registration in the glass census.
public struct QGlassCensusEntry: Sendable, Equatable {
    public enum Kind: String, Sendable { case frame, container, shape }
    public enum Source: String, Sendable { case swiftUI, appKit }

    public var kind: Kind
    public var depth: Int
    public var container: String?
    public var parent: QGlassParent
    public var source: Source

    public init(kind: Kind, depth: Int, container: String?, parent: QGlassParent, source: Source = .swiftUI) {
        self.kind = kind
        self.depth = depth
        self.container = container
        self.parent = parent
        self.source = source
    }
}

/// The preference every `QGlass` and `QGlassBand` contributes to. Read it with
/// `.onPreferenceChange(QGlassCensus.self)` on a surface root laid out offscreen.
public struct QGlassCensus: PreferenceKey {
    public static let defaultValue: [QGlassCensusEntry] = []
    public static func reduce(value: inout [QGlassCensusEntry], nextValue: () -> [QGlassCensusEntry]) {
        value.append(contentsOf: nextValue())
    }

    /// Per-surface budget (UI-PRD 3.5): 1 frame, 2 containers, 8 depth-1 shapes.
    public static let maxFrames = 1
    public static let maxContainers = 2
    public static let maxShapes = 8

    /// Breaches of the glass depth rule and budget; empty when the surface complies.
    public static func violations(_ entries: [QGlassCensusEntry]) -> [String] {
        var out: [String] = []
        let frames = entries.filter { $0.kind == .frame }
        let containers = entries.filter { $0.kind == .container }
        let shapes = entries.filter { $0.kind == .shape }
        if frames.count > maxFrames { out.append("\(frames.count) frames (max \(maxFrames))") }
        for f in frames where f.depth != 0 { out.append("frame at depth \(f.depth)") }
        if containers.count > maxContainers { out.append("\(containers.count) containers (max \(maxContainers))") }
        let ids = containers.compactMap(\.container)
        if Set(ids).count != ids.count { out.append("a band has more than one container") }
        for c in containers where c.parent != .band { out.append("container \(c.container ?? "?") not on a band") }
        if shapes.count > maxShapes { out.append("\(shapes.count) depth-1 shapes (max \(maxShapes))") }
        for s in shapes {
            if s.depth != 1 { out.append("glass at depth \(s.depth)") }
            if s.parent != .band { out.append("glass over \(s.parent.rawValue)") }
            if s.parent == .band, s.container == nil { out.append("glass on a band outside its container") }
        }
        return out
    }

    /// The entry an AppKit glass frame contributes (`GlassBackground`, `NSGlassEffectView`).
    public static let appKitFrame = QGlassCensusEntry(kind: .frame, depth: 0, container: nil, parent: .none, source: .appKit)

    /// AppKit glass in a view tree (N4). An outermost `NSGlassEffectView` (or, before macOS 26,
    /// the behind-window `NSVisualEffectView` that stands in for it) is the frame. Each
    /// `NSGlassEffectContainerView` is a container with its own id (its `ObjectIdentifier`) and
    /// acts as a band: glass directly inside it is a legitimate depth-1 control. Glass inside
    /// glass outside a container is reported at its real depth over `.glass`.
    @MainActor public static func appKitEntries(in root: NSView) -> [QGlassCensusEntry] {
        var out: [QGlassCensusEntry] = []
        func walk(_ v: NSView, glassDepth: Int?, container: String?) {
            var depth = glassDepth
            var inContainer = container
            if isAppKitGlass(v) {
                if let container {
                    // A control in a container: depth 1 above the frame, on the container's band.
                    let d = (glassDepth ?? 0) + 1
                    out.append(QGlassCensusEntry(kind: .shape, depth: d, container: container, parent: .band, source: .appKit))
                    depth = d
                } else {
                    let d = (glassDepth ?? -1) + 1
                    out.append(QGlassCensusEntry(kind: d == 0 ? .frame : .shape, depth: d, container: nil,
                                                 parent: glassDepth == nil ? .none : .glass, source: .appKit))
                    depth = d
                }
                inContainer = nil   // glass inside this glass is no longer directly in the container
            } else if isAppKitContainer(v) {
                let id = "appkit-\(UInt(bitPattern: ObjectIdentifier(v).hashValue))"
                out.append(QGlassCensusEntry(kind: .container, depth: 1, container: id, parent: .band, source: .appKit))
                inContainer = id
            }
            var children = v.subviews
            if #available(macOS 26.0, *), let glass = v as? NSGlassEffectView, let content = glass.contentView,
               !content.isDescendant(of: v) {
                children.append(content)
            }
            for s in children { walk(s, glassDepth: depth, container: inContainer) }
        }
        walk(root, glassDepth: nil, container: nil)
        return out
    }

    @MainActor static func isAppKitGlass(_ v: NSView) -> Bool {
        if #available(macOS 26.0, *) { return v is NSGlassEffectView }
        if let e = v as? NSVisualEffectView { return e.blendingMode == .behindWindow }
        return false
    }

    @MainActor static func isAppKitContainer(_ v: NSView) -> Bool {
        if #available(macOS 26.0, *) { return v is NSGlassEffectContainerView }
        return false
    }
}

public extension View {
    /// Declares what this subtree sits on, so glass placed inside it is checked against the depth
    /// rule. Plates, wells and popovers mark themselves (`.qGlassParent(.plate)`).
    func qGlassParent(_ parent: QGlassParent) -> some View {
        transformEnvironment(\.qGlassContext) { ctx in
            ctx.parent = parent
            if parent != .band { ctx.container = nil }
        }
    }

    /// Registers the AppKit glass frame this SwiftUI tree is hosted in (N4): `FloatingPanel` and
    /// `GlassBackground` draw the depth-0 frame in AppKit, so the hosted root declares it here.
    func qGlassHostedFrame() -> some View {
        transformEnvironment(\.qGlassContext) { ctx in
            ctx = QGlassContext(parent: .glass, container: nil, glassDepth: 0)
        }
        .transformPreference(QGlassCensus.self) { $0.insert(QGlassCensus.appKitFrame, at: 0) }
    }
}

// MARK: - QGlass

/// A piece of Liquid Glass behind `content`.
///
/// ```swift
/// QGlassBand("footer") {
///     QGlass(.capsule, interactive: true) { Label("Paste", systemImage: "doc.on.clipboard").padding(8) }
/// }
/// ```
/// Real glass on macOS 26 (`glassEffect`), the regular material before; under Reduce
/// Transparency or Increase Contrast an opaque `plateSolid` with an edge; with an injected
/// `\.qGlassRenderer`, whatever it draws.
public struct QGlass<Content: View>: View {
    public enum Role: Sendable {
        /// The whole panel (depth 0).
        case frame
        /// A control on a clear band (depth 1).
        case control
    }

    public var shape: QGlassShape
    public var role: Role
    public var interactive: Bool
    public var tint: UInt32?
    private let content: Content

    @Environment(\.qTheme) private var theme
    @Environment(\.qGlassContext) private var context
    @Environment(\.qGlassRenderer) private var renderer

    public init(_ shape: QGlassShape = .capsule, role: Role = .control, interactive: Bool = false,
                tint: UInt32? = nil, @ViewBuilder content: () -> Content) {
        self.shape = shape
        self.role = role
        self.interactive = interactive
        self.tint = tint
        self.content = content()
    }

    /// The depth this glass lands at in its context.
    var depth: Int {
        switch role {
        case .frame: context.glassDepth.map { $0 + 1 } ?? 0
        case .control: (context.glassDepth ?? 0) + 1
        }
    }

    var entry: QGlassCensusEntry {
        QGlassCensusEntry(kind: role == .frame ? .frame : .shape, depth: depth,
                          container: context.container, parent: context.parent)
    }

    public var body: some View {
        let d = depth
        let e = entry
        surface(depth: d)
            .transformEnvironment(\.qGlassContext) { ctx in
                ctx = QGlassContext(parent: .glass, container: nil, glassDepth: d)
            }
            .transformPreference(QGlassCensus.self) { $0.insert(e, at: 0) }
    }

    @ViewBuilder private func surface(depth: Int) -> some View {
        if let renderer {
            content.background {
                renderer.background(for: QGlassRequest(shape: shape, depth: depth, interactive: interactive,
                                                       tint: tint, scheme: theme.scheme))
            }
        } else if theme.rendering.opaque {
            let fill = theme.color(role == .frame ? .base : .plateSolid)
            let edge = theme.rendering.increaseContrast ? theme.color(.line) : theme.color(.hairline)
            switch shape {
            case .roundedRect(let r):
                content.background(fill, in: RoundedRectangle(cornerRadius: r, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(edge, lineWidth: QStroke.hairline) }
            case .capsule:
                content.background(fill, in: Capsule()).overlay { Capsule().strokeBorder(edge, lineWidth: QStroke.hairline) }
            case .circle:
                content.background(fill, in: Circle()).overlay { Circle().strokeBorder(edge, lineWidth: QStroke.hairline) }
            }
        } else if #available(macOS 26.0, *) {
            let glass = makeGlass()
            switch shape {
            case .roundedRect(let r): content.glassEffect(glass, in: RoundedRectangle(cornerRadius: r, style: .continuous))
            case .capsule: content.glassEffect(glass, in: Capsule())
            case .circle: content.glassEffect(glass, in: Circle())
            }
        } else {
            switch shape {
            case .roundedRect(let r): content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: r, style: .continuous))
            case .capsule: content.background(.regularMaterial, in: Capsule())
            case .circle: content.background(.regularMaterial, in: Circle())
            }
        }
    }

    @available(macOS 26.0, *)
    private func makeGlass() -> Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(Color.q(tint)) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}

// MARK: - QGlassBand

/// A clear band's single glass container (UI-PRD 3.5): all depth-1 glass of one band goes inside
/// one `QGlassBand`, so the shapes merge and morph (`GlassEffectContainer` on macOS 26).
public struct QGlassBand<Content: View>: View {
    public var id: String
    public var spacing: CGFloat?
    private let content: Content

    public init(_ id: String, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.id = id
        self.spacing = spacing
        self.content = content()
    }

    @Environment(\.qGlassContext) private var context

    public var body: some View {
        let entry = QGlassCensusEntry(kind: .container, depth: 1, container: id, parent: context.parent)
        let bandID = id
        container
            .transformEnvironment(\.qGlassContext) { ctx in
                ctx.parent = .band
                ctx.container = bandID
            }
            .transformPreference(QGlassCensus.self) { $0.insert(entry, at: 0) }
    }

    @ViewBuilder private var container: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
