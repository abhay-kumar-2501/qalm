import CoreGraphics

/// The 4 pt grid and standard measures (UI-PRD 3.4). Constants: the space scale is part of the
/// schema, not of a theme's personality. Theme-specific shape values are on `ResolvedTheme.shape`.
public enum QSpace {
    public static let s1: CGFloat = 2
    public static let s2: CGFloat = 4
    public static let s3: CGFloat = 8
    public static let s4: CGFloat = 12
    public static let s5: CGFloat = 16
    public static let s6: CGFloat = 24
    public static let s7: CGFloat = 32
    public static let s8: CGFloat = 48

    private static let m = QalmTheme.ShapeTable.standard
    /// Header band height (the command bar uses `commandBarHeader`).
    public static let headerBand = CGFloat(m.headerBand)
    public static let commandBarHeader = CGFloat(m.commandBarHeader)
    public static let footerBand = CGFloat(m.footerBand)
    /// Body padding (lists use `listPadding`).
    public static let bodyPadding = CGFloat(m.bodyPadding)
    public static let listPadding = CGFloat(m.listPadding)
    public static let platePadding = CGFloat(m.platePadding)
    public static let platePaddingCompact = CGFloat(m.platePaddingCompact)
    /// Gap between plates.
    public static let plateGap = CGFloat(m.plateGap)
    public static let rowHeight = CGFloat(m.rowHeight)
    public static let rowHeightCompact = CGFloat(m.rowHeightCompact)
    public static let rowHeightTwoLine = CGFloat(m.rowHeightTwoLine)
    public static let controlHeight = CGFloat(m.controlHeight)
    public static let controlHeightLarge = CGFloat(m.controlHeightLarge)
    public static let controlHeightSmall = CGFloat(m.controlHeightSmall)
    /// Smallest pointer target (UI-PRD 7.1).
    public static let minHitTarget = CGFloat(m.minHitTarget)
}
