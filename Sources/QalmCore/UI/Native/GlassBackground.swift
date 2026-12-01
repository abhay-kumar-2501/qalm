import AppKit

/// The AppKit background of floating panels and the command bar: Liquid Glass
/// (`NSGlassEffectView`) on macOS 26, the `.popover` visual effect material before. Standard
/// corner radius, no tint and no custom edge; the system handles light and dark, Reduce
/// Transparency and Increase Contrast.
@MainActor public enum GlassBackground {
    /// Wraps `content` (pinned to all edges) in the panel background.
    public static func make(containing content: NSView,
                            cornerRadius: CGFloat = NativeMetrics.panelCornerRadius) -> NSView {
        content.translatesAutoresizingMaskIntoConstraints = false
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.style = .regular
            glass.contentView = content
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    /// True when `view` is a background made by `make` (glass, or the material before macOS 26).
    public static func isGlassBackground(_ view: NSView?) -> Bool {
        guard let view else { return false }
        if #available(macOS 26.0, *) { return view is NSGlassEffectView }
        return view is NSVisualEffectView
    }
}
