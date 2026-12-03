import CoreGraphics

/// Corner radii and strokes (UI-PRD 3.4). Corners are `.continuous` and concentric.
public enum QRadius {
    private static let m = QalmTheme.ShapeTable.standard
    /// Every floating panel.
    public static let frame = CGFloat(m.frame)
    /// Panels 360 pt wide or narrower.
    public static let frameCompact = CGFloat(m.frameCompact)
    public static let plate = CGFloat(m.plate)
    public static let plateCompact = CGFloat(m.plateCompact)
    /// Buttons, fields, rows, tiles.
    public static let control = CGFloat(m.control)
    public static let keycap = CGFloat(m.keycap)
    /// A capsule: use `Capsule()`; this is the legacy "999" for code that needs a number.
    public static let chip: CGFloat = 999

    /// The frame radius for a panel width.
    public static func frame(width: CGFloat) -> CGFloat { width <= 360 ? frameCompact : frame }

    /// Concentric inner radius: outer minus the gap, never under 4.
    public static func inner(outer: CGFloat, gap: CGFloat) -> CGFloat { max(outer - gap, CGFloat(m.minInnerRadius)) }
}

public enum QStroke {
    private static let m = QalmTheme.ShapeTable.standard
    public static let hairline = CGFloat(m.hairline)
    public static let data = CGFloat(m.dataStroke)
    public static let gauge = CGFloat(m.gaugeStroke)
    public static let dial = CGFloat(m.dialStroke)
    public static let beam = CGFloat(m.beam)
}
