import Foundation

// Lumen v1, the token seam (UI-PRD 3.10). `QalmTheme` is plain data: palettes, type, shape and
// motion tables. It is `Codable` so a later release can load user themes from JSON; within
// schema v1 tokens may be added (with defaults, so older files still decode) but never removed
// or renamed. A breaking change is schema v2 with `QalmTheme.migrate(from:)`.
//
// Views never read a theme directly: they read `ResolvedTheme` from `\.qTheme`.

/// Dark or light appearance.
public enum QScheme: String, Codable, Sendable, CaseIterable {
    case dark, light
    public var isDark: Bool { self == .dark }
}

public struct QalmTheme: Codable, Sendable, Equatable, Identifiable {
    /// The schema this build reads and writes.
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var dark: Palette
    public var light: Palette
    public var type: TypeTable
    public var shape: ShapeTable
    public var motion: MotionTable
    /// A text transform for labels; `nil` (the default) draws labels as written (UI-PRD 3.3).
    public var labelCase: LabelCase?

    public init(id: String, name: String, dark: Palette, light: Palette,
                type: TypeTable = .standard, shape: ShapeTable = .standard, motion: MotionTable = .standard,
                labelCase: LabelCase? = nil, schemaVersion: Int = QalmTheme.currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.dark = dark
        self.light = light
        self.type = type
        self.shape = shape
        self.motion = motion
        self.labelCase = labelCase
    }

    public func palette(_ scheme: QScheme) -> Palette { scheme == .dark ? dark : light }

    public enum LabelCase: String, Codable, Sendable { case uppercase, lowercase }

    /// Brings an older schema up to `currentSchemaVersion`. v1 is the first schema, so the only
    /// supported input is v1; anything else is rejected and the caller falls back to the default.
    public static func migrate(from theme: QalmTheme) throws -> QalmTheme {
        guard theme.schemaVersion == currentSchemaVersion else {
            throw ThemeError.unsupportedSchema(theme.schemaVersion)
        }
        return theme
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, dark, light, type, shape, motion, labelCase
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        dark = try c.decode(Palette.self, forKey: .dark)
        light = try c.decode(Palette.self, forKey: .light)
        type = try c.decodeIfPresent(TypeTable.self, forKey: .type) ?? .standard
        shape = try c.decodeIfPresent(ShapeTable.self, forKey: .shape) ?? .standard
        motion = try c.decodeIfPresent(MotionTable.self, forKey: .motion) ?? .standard
        labelCase = try c.decodeIfPresent(LabelCase.self, forKey: .labelCase)
    }
}

public enum ThemeError: Error, Equatable {
    case unsupportedSchema(Int)
    case contrast([String])
}

// MARK: - Palette

public extension QalmTheme {
    /// Where a palette's accent comes from.
    enum AccentSource: String, Codable, Sendable {
        /// `accent`, `accentFill` and `onAccent` are authored.
        case fixed
        /// `accentFill` is the user's macOS accent (`NSColor.controlAccentColor`); `onAccent` is
        /// black or white, whichever contrasts more; `accent` for text is `textPrimary`, because an
        /// arbitrary accent cannot be guaranteed 4.5:1 (UI-PRD 3.2.2, `system` theme).
        case system
    }

    /// One appearance's colours (UI-PRD 3.2.1). Text and state tokens are opaque sRGB hex;
    /// surfaces that are translucent are described by a colour and an opacity.
    struct Palette: Codable, Sendable, Equatable {
        public var base: UInt32
        public var plateSolid: UInt32
        public var well: UInt32
        public var line: UInt32
        public var textPrimary: UInt32
        public var textSecondary: UInt32
        public var textTertiary: UInt32
        public var accent: UInt32
        public var accentFill: UInt32
        public var onAccent: UInt32
        public var series2: UInt32
        public var series3: UInt32
        public var normal: UInt32
        public var caution: UInt32
        public var warning: UInt32
        public var accentSource: AccentSource
        /// Decorative dividers: white 10% (dark), black 10% (light).
        public var hairline: UInt32
        public var hairlineOpacity: Double
        /// `body` = `base` at this opacity (80% dark, 86% light). These are floors: lowering
        /// either fails `ThemeContrastTests`.
        public var bodyOpacity: Double
        /// `plate` = `plateTint` at `plateOpacity` over `body` (dark: base 50%; light: white 55%).
        public var plateTint: UInt32
        public var plateOpacity: Double
        /// `selection` = `plate` plus `accentFill` at this opacity (30% dark, 14% light).
        public var selectionOpacity: Double
        /// `lensScrim` = `base` at this opacity (84% dark, 86% light), the desktop element disc.
        public var lensScrimOpacity: Double

        public init(base: UInt32, plateSolid: UInt32, well: UInt32, line: UInt32,
                    textPrimary: UInt32, textSecondary: UInt32, textTertiary: UInt32,
                    accent: UInt32, accentFill: UInt32, onAccent: UInt32,
                    series2: UInt32, series3: UInt32,
                    normal: UInt32, caution: UInt32, warning: UInt32,
                    accentSource: AccentSource = .fixed, dark: Bool) {
            self.base = base
            self.plateSolid = plateSolid
            self.well = well
            self.line = line
            self.textPrimary = textPrimary
            self.textSecondary = textSecondary
            self.textTertiary = textTertiary
            self.accent = accent
            self.accentFill = accentFill
            self.onAccent = onAccent
            self.series2 = series2
            self.series3 = series3
            self.normal = normal
            self.caution = caution
            self.warning = warning
            self.accentSource = accentSource
            let d = Self.defaults(dark: dark)
            hairline = d.hairline
            hairlineOpacity = d.hairlineOpacity
            bodyOpacity = d.bodyOpacity
            plateTint = d.plateTint ?? base
            plateOpacity = d.plateOpacity
            selectionOpacity = d.selectionOpacity
            lensScrimOpacity = d.lensScrimOpacity
        }

        /// True for a dark palette: decided by the base's luminance, so a decoded palette needs no flag.
        public var isDark: Bool { QContrast.luminance(base) < 0.5 }

        struct Defaults {
            var hairline: UInt32, hairlineOpacity: Double, bodyOpacity: Double
            var plateTint: UInt32?, plateOpacity: Double, selectionOpacity: Double, lensScrimOpacity: Double
        }

        static func defaults(dark: Bool) -> Defaults {
            dark ? Defaults(hairline: 0xFFFFFF, hairlineOpacity: 0.10, bodyOpacity: 0.80, plateTint: nil,
                            plateOpacity: 0.50, selectionOpacity: 0.30, lensScrimOpacity: 0.84)
                 : Defaults(hairline: 0x000000, hairlineOpacity: 0.10, bodyOpacity: 0.86, plateTint: 0xFFFFFF,
                            plateOpacity: 0.55, selectionOpacity: 0.14, lensScrimOpacity: 0.86)
        }

        private enum CodingKeys: String, CodingKey {
            case base, plateSolid, well, line, textPrimary, textSecondary, textTertiary, accent, accentFill,
                 onAccent, series2, series3, normal, caution, warning, accentSource, hairline, hairlineOpacity,
                 bodyOpacity, plateTint, plateOpacity, selectionOpacity, lensScrimOpacity
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            base = try c.hex(.base)
            plateSolid = try c.hex(.plateSolid)
            well = try c.hex(.well)
            line = try c.hex(.line)
            textPrimary = try c.hex(.textPrimary)
            textSecondary = try c.hex(.textSecondary)
            textTertiary = try c.hex(.textTertiary)
            accentSource = try c.decodeIfPresent(AccentSource.self, forKey: .accentSource) ?? .fixed
            accent = try c.hexIfPresent(.accent) ?? textPrimary
            accentFill = try c.hexIfPresent(.accentFill) ?? accent
            onAccent = try c.hexIfPresent(.onAccent) ?? QContrast.bestOn(accentFill)
            series2 = try c.hex(.series2)
            series3 = try c.hex(.series3)
            normal = try c.hex(.normal)
            caution = try c.hex(.caution)
            warning = try c.hex(.warning)
            let d = Self.defaults(dark: QContrast.luminance(base) < 0.5)
            hairline = try c.hexIfPresent(.hairline) ?? d.hairline
            hairlineOpacity = try c.decodeIfPresent(Double.self, forKey: .hairlineOpacity) ?? d.hairlineOpacity
            bodyOpacity = try c.decodeIfPresent(Double.self, forKey: .bodyOpacity) ?? d.bodyOpacity
            plateTint = try c.hexIfPresent(.plateTint) ?? d.plateTint ?? base
            plateOpacity = try c.decodeIfPresent(Double.self, forKey: .plateOpacity) ?? d.plateOpacity
            selectionOpacity = try c.decodeIfPresent(Double.self, forKey: .selectionOpacity) ?? d.selectionOpacity
            lensScrimOpacity = try c.decodeIfPresent(Double.self, forKey: .lensScrimOpacity) ?? d.lensScrimOpacity
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            func h(_ v: UInt32, _ k: CodingKeys) throws { try c.encode(QHex.string(v), forKey: k) }
            try h(base, .base); try h(plateSolid, .plateSolid); try h(well, .well); try h(line, .line)
            try h(textPrimary, .textPrimary); try h(textSecondary, .textSecondary); try h(textTertiary, .textTertiary)
            try h(accent, .accent); try h(accentFill, .accentFill); try h(onAccent, .onAccent)
            try h(series2, .series2); try h(series3, .series3)
            try h(normal, .normal); try h(caution, .caution); try h(warning, .warning)
            try c.encode(accentSource, forKey: .accentSource)
            try h(hairline, .hairline); try c.encode(hairlineOpacity, forKey: .hairlineOpacity)
            try c.encode(bodyOpacity, forKey: .bodyOpacity)
            try h(plateTint, .plateTint); try c.encode(plateOpacity, forKey: .plateOpacity)
            try c.encode(selectionOpacity, forKey: .selectionOpacity)
            try c.encode(lensScrimOpacity, forKey: .lensScrimOpacity)
        }
    }
}

/// Hex colours in theme JSON: `"#RRGGBB"` (written) or a number (also read).
public enum QHex {
    public static func string(_ v: UInt32) -> String { String(format: "#%06X", v & 0xFFFFFF) }

    public static func parse(_ s: String) -> UInt32? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { t.removeFirst() } else if t.lowercased().hasPrefix("0x") { t.removeFirst(2) }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        return v
    }
}

extension KeyedDecodingContainer {
    func hex(_ key: Key) throws -> UInt32 {
        guard let v = try hexIfPresent(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "missing colour"))
        }
        return v
    }

    func hexIfPresent(_ key: Key) throws -> UInt32? {
        guard contains(key) else { return nil }
        if let n = try? decode(UInt32.self, forKey: key) {
            guard n <= 0xFFFFFF else {
                throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "colour out of range")
            }
            return n
        }
        let s = try decode(String.self, forKey: key)
        guard let v = QHex.parse(s) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "bad colour \(s)")
        }
        return v
    }

    /// The value for `key`, or `fallback` when the key is absent (additive tokens).
    func value<T: Decodable>(_ key: Key, or fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}

// MARK: - Type

public extension QalmTheme {
    /// One row of the type table (UI-PRD 3.3).
    struct TypeSpec: Codable, Sendable, Equatable {
        public enum Family: String, Codable, Sendable {
            /// SF Pro, default width.
            case pro
            /// SF Pro Expanded: units and labels.
            case proExpanded
            /// SF Mono: dense data and code.
            case mono
        }
        public enum Weight: String, Codable, Sendable { case light, regular, medium, semibold, bold, heavy }

        public var family: Family
        public var size: Double
        public var lineHeight: Double
        public var weight: Weight
        public var tracking: Double
        /// Tabular (monospaced) digits.
        public var tabular: Bool

        public init(_ family: Family, _ size: Double, line: Double, _ weight: Weight,
                    tracking: Double = 0, tabular: Bool = false) {
            self.family = family
            self.size = size
            self.lineHeight = line
            self.weight = weight
            self.tracking = tracking
            self.tabular = tabular
        }
    }

    /// The type table, keyed by `QFont.Token` raw values. Missing rows fall back to `standard`.
    struct TypeTable: Codable, Sendable, Equatable {
        public var specs: [String: TypeSpec]

        public init(specs: [String: TypeSpec]) { self.specs = specs }

        public func spec(_ token: QFont.Token) -> TypeSpec {
            specs[token.rawValue] ?? Self.standard.specs[token.rawValue] ?? Self.fallback
        }

        private static let fallback = TypeSpec(.pro, 13, line: 18, .regular)

        public init(from decoder: any Decoder) throws {
            let decoded = try decoder.singleValueContainer().decode([String: TypeSpec].self)
            specs = Self.standard.specs.merging(decoded) { _, new in new }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(specs)
        }

        /// UI-PRD 3.3.
        public static let standard = TypeTable(specs: [
            QFont.Token.display.rawValue: TypeSpec(.pro, 32, line: 38, .semibold, tracking: -0.6),
            QFont.Token.numeralXL.rawValue: TypeSpec(.pro, 52, line: 54, .medium, tracking: -1.5, tabular: true),
            QFont.Token.numeralL.rawValue: TypeSpec(.pro, 32, line: 36, .semibold, tracking: -0.8, tabular: true),
            QFont.Token.numeralM.rawValue: TypeSpec(.pro, 20, line: 24, .semibold, tracking: -0.3, tabular: true),
            QFont.Token.field.rawValue: TypeSpec(.pro, 26, line: 32, .regular, tracking: -0.3),
            QFont.Token.title.rawValue: TypeSpec(.pro, 15, line: 20, .semibold),
            QFont.Token.rowTitle.rawValue: TypeSpec(.pro, 14, line: 20, .medium),
            QFont.Token.body.rawValue: TypeSpec(.pro, 13, line: 18, .regular),
            QFont.Token.headline.rawValue: TypeSpec(.pro, 13, line: 18, .semibold),
            QFont.Token.value.rawValue: TypeSpec(.mono, 14, line: 18, .medium),
            QFont.Token.data.rawValue: TypeSpec(.mono, 12, line: 16, .regular),
            QFont.Token.code.rawValue: TypeSpec(.mono, 12, line: 17, .regular),
            QFont.Token.label.rawValue: TypeSpec(.proExpanded, 11, line: 14, .medium, tracking: 0.2),
            QFont.Token.caption.rawValue: TypeSpec(.pro, 11, line: 14, .regular),
            QFont.Token.keycap.rawValue: TypeSpec(.pro, 11, line: 14, .semibold),
            QFont.Token.micro.rawValue: TypeSpec(.mono, 10, line: 12, .medium, tracking: 0.2),
            QFont.Token.menuBar.rawValue: TypeSpec(.mono, 11, line: 14, .medium),
        ])
    }
}

// MARK: - Shape

public extension QalmTheme {
    /// Space, measures, radii and strokes (UI-PRD 3.4). All in points.
    struct ShapeTable: Codable, Sendable, Equatable {
        // Radii
        public var frame: Double = 26
        public var frameCompact: Double = 20
        public var plate: Double = 16
        public var plateCompact: Double = 12
        public var control: Double = 10
        public var keycap: Double = 6
        public var minInnerRadius: Double = 4
        // Strokes
        public var hairline: Double = 1
        public var dataStroke: Double = 1.5
        public var gaugeStroke: Double = 4
        public var dialStroke: Double = 8
        public var beam: Double = 2
        public var focusRing: Double = 2
        public var focusRingContrast: Double = 3
        // Measures
        public var headerBand: Double = 52
        public var commandBarHeader: Double = 72
        public var footerBand: Double = 44
        public var bodyPadding: Double = 12
        public var listPadding: Double = 8
        public var platePadding: Double = 16
        public var platePaddingCompact: Double = 12
        public var plateGap: Double = 10
        public var rowHeight: Double = 44
        public var rowHeightCompact: Double = 32
        public var rowHeightTwoLine: Double = 56
        public var controlHeight: Double = 30
        public var controlHeightLarge: Double = 36
        public var controlHeightSmall: Double = 22
        public var minHitTarget: Double = 24

        public init() {}

        public static let standard = ShapeTable()

        private enum CodingKeys: String, CodingKey {
            case frame, frameCompact, plate, plateCompact, control, keycap, minInnerRadius,
                 hairline, dataStroke, gaugeStroke, dialStroke, beam, focusRing, focusRingContrast,
                 headerBand, commandBarHeader, footerBand, bodyPadding, listPadding, platePadding,
                 platePaddingCompact, plateGap, rowHeight, rowHeightCompact, rowHeightTwoLine,
                 controlHeight, controlHeightLarge, controlHeightSmall, minHitTarget
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = ShapeTable()
            frame = try c.value(.frame, or: d.frame)
            frameCompact = try c.value(.frameCompact, or: d.frameCompact)
            plate = try c.value(.plate, or: d.plate)
            plateCompact = try c.value(.plateCompact, or: d.plateCompact)
            control = try c.value(.control, or: d.control)
            keycap = try c.value(.keycap, or: d.keycap)
            minInnerRadius = try c.value(.minInnerRadius, or: d.minInnerRadius)
            hairline = try c.value(.hairline, or: d.hairline)
            dataStroke = try c.value(.dataStroke, or: d.dataStroke)
            gaugeStroke = try c.value(.gaugeStroke, or: d.gaugeStroke)
            dialStroke = try c.value(.dialStroke, or: d.dialStroke)
            beam = try c.value(.beam, or: d.beam)
            focusRing = try c.value(.focusRing, or: d.focusRing)
            focusRingContrast = try c.value(.focusRingContrast, or: d.focusRingContrast)
            headerBand = try c.value(.headerBand, or: d.headerBand)
            commandBarHeader = try c.value(.commandBarHeader, or: d.commandBarHeader)
            footerBand = try c.value(.footerBand, or: d.footerBand)
            bodyPadding = try c.value(.bodyPadding, or: d.bodyPadding)
            listPadding = try c.value(.listPadding, or: d.listPadding)
            platePadding = try c.value(.platePadding, or: d.platePadding)
            platePaddingCompact = try c.value(.platePaddingCompact, or: d.platePaddingCompact)
            plateGap = try c.value(.plateGap, or: d.plateGap)
            rowHeight = try c.value(.rowHeight, or: d.rowHeight)
            rowHeightCompact = try c.value(.rowHeightCompact, or: d.rowHeightCompact)
            rowHeightTwoLine = try c.value(.rowHeightTwoLine, or: d.rowHeightTwoLine)
            controlHeight = try c.value(.controlHeight, or: d.controlHeight)
            controlHeightLarge = try c.value(.controlHeightLarge, or: d.controlHeightLarge)
            controlHeightSmall = try c.value(.controlHeightSmall, or: d.controlHeightSmall)
            minHitTarget = try c.value(.minHitTarget, or: d.minHitTarget)
        }
    }
}

// MARK: - Motion

public extension QalmTheme {
    /// A SwiftUI spring, `.spring(response:dampingFraction:)`.
    struct Spring: Codable, Sendable, Equatable {
        public var response: Double
        public var damping: Double
        public init(_ response: Double, _ damping: Double) {
            self.response = response
            self.damping = damping
        }
    }

    /// Motion table (UI-PRD 3.7.1). Every value is one-shot.
    struct MotionTable: Codable, Sendable, Equatable {
        public var glide = Spring(0.18, 0.90)
        public var select = Spring(0.22, 0.86)
        public var settle = Spring(0.32, 0.86)
        public var press = Spring(0.20, 0.70)
        public var pressScale: Double = 0.97
        public var morphOpen = Spring(0.38, 0.78)
        public var morphClose = Spring(0.28, 0.90)
        public var value: Double = 0.24
        public var level: Double = 0.9
        public var surfaceIn: Double = 0.12
        public var surfaceInScale: Double = 0.985
        public var surfaceOut: Double = 0.08
        public var resize: Double = 0.16
        public var spark: Double = 0.45
        public var sparkRise: Double = 0.08
        public var sweep: Double = 1.1
        public var staggerStep: Double = 0.020
        public var staggerCap: Double = 0.12
        public var fade: Double = 0.12

        public init() {}

        public static let standard = MotionTable()

        private enum CodingKeys: String, CodingKey {
            case glide, select, settle, press, pressScale, morphOpen, morphClose, value, level, surfaceIn,
                 surfaceInScale, surfaceOut, resize, spark, sparkRise, sweep, staggerStep, staggerCap, fade
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = MotionTable()
            glide = try c.value(.glide, or: d.glide)
            select = try c.value(.select, or: d.select)
            settle = try c.value(.settle, or: d.settle)
            press = try c.value(.press, or: d.press)
            pressScale = try c.value(.pressScale, or: d.pressScale)
            morphOpen = try c.value(.morphOpen, or: d.morphOpen)
            morphClose = try c.value(.morphClose, or: d.morphClose)
            value = try c.value(.value, or: d.value)
            level = try c.value(.level, or: d.level)
            surfaceIn = try c.value(.surfaceIn, or: d.surfaceIn)
            surfaceInScale = try c.value(.surfaceInScale, or: d.surfaceInScale)
            surfaceOut = try c.value(.surfaceOut, or: d.surfaceOut)
            resize = try c.value(.resize, or: d.resize)
            spark = try c.value(.spark, or: d.spark)
            sparkRise = try c.value(.sparkRise, or: d.sparkRise)
            sweep = try c.value(.sweep, or: d.sweep)
            staggerStep = try c.value(.staggerStep, or: d.staggerStep)
            staggerCap = try c.value(.staggerCap, or: d.staggerCap)
            fade = try c.value(.fade, or: d.fade)
        }
    }
}
