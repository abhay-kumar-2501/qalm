import Foundation

// Setting keys that more than one target reads or writes. A key lives here once two features
// need it, so its name and type cannot drift apart. Feature-private keys stay in their target.
// Static names carry their feature prefix so they never collide with a feature's own extension.

public extension SettingKey where Value == Bool {
    /// Set once the first-run onboarding has been finished or skipped.
    static var onboardingCompleted: SettingKey<Bool> { SettingKey<Bool>("app.onboardingCompleted", default: false) }
    /// `shell.v2NoticeShown` (v2 spec 2.8 step 5): the "what changed" notice for users coming from
    /// v1 has been shown. Set when it opens, so it appears once.
    static var v2NoticeShown: SettingKey<Bool> { SettingKey<Bool>("shell.v2NoticeShown", default: false) }
    /// `sensors.undocumented`, default on (spec 4.4, 11.1). Off: undocumented probes are never
    /// built. Written by Settings > Sensors and onboarding step 6; read by the hub and the scale.
    static var sensorsUndocumented: SettingKey<Bool> { SettingKey("sensors.undocumented", default: true) }
    /// `sensors.showWiFiName`, default off (needs Location, spec 11.3).
    static var sensorsShowWiFiName: SettingKey<Bool> { SettingKey("sensors.showWiFiName", default: false) }
    /// `sensors.allBluetoothDevices`, default off (needs Bluetooth, spec 11.3).
    static var sensorsAllBluetoothDevices: SettingKey<Bool> { SettingKey("sensors.allBluetoothDevices", default: false) }
    /// `telemetry.keepHistory`, default on (spec 4.2, 4.3, 11.1): the hub keeps its ring buffers
    /// filling while no dashboard is open. Written by Settings > Telemetry; read by the hub.
    static var telemetryKeepHistory: SettingKey<Bool> { SettingKey("telemetry.keepHistory", default: true) }
    /// `island.readout.enabled`, default on (spec 8, 11.1, 11.2): the menu bar readout. Written by
    /// onboarding step 6 and Settings > Island & Menu Bar; read by the readout.
    static var islandReadoutEnabled: SettingKey<Bool> { SettingKey("island.readout.enabled", default: true) }
    /// `claude.copyFallback`, default off (spec 5.2: it briefly replaces and restores the
    /// pasteboard). Written by Settings > Claude; read by QalmClaude for `claude.selection` and
    /// the chat chip.
    static var claudeCopyFallback: SettingKey<Bool> { SettingKey("claude.copyFallback", default: false) }
}

public extension SettingKey where Value == String {
    /// `claude.model`: the default chat model, a `ClaudeModel` raw value. Written by Settings >
    /// Claude; read by QalmClaude.
    static var claudeModel: SettingKey<String> { SettingKey("claude.model", default: ClaudeModel.opus.rawValue) }
}

/// One field of the menu bar readout (spec 8.1): the readout's own field type, also written by
/// the Telemetry inspector's "Pin to menu bar". Stored as `metric`, `format` and an optional
/// `chargingSubstitute`.
public struct ReadoutPin: Codable, Sendable, Equatable, Hashable {
    /// The readout's formats: `glyph`, `shortLabel` or `bare`.
    public enum Format: String, Codable, Sendable, CaseIterable { case glyph, shortLabel, bare }

    public var metric: MetricID
    public var format: Format
    /// Shown instead of `metric` while `battery.isCharging` is true. Nil for fields the user picked.
    public var chargingSubstitute: MetricID?

    public init(metric: MetricID, format: Format = .bare, chargingSubstitute: MetricID? = nil) {
        self.metric = metric
        self.format = format
        self.chargingSubstitute = chargingSubstitute
    }

    /// At most this many fields are shown (spec 8.1).
    public static let maxFields = 4

    /// The spec 8.1 default fields, used to seed the list when the first pin is added to an
    /// empty (meaning "use the defaults") list.
    public static let defaults: [ReadoutPin] = [
        ReadoutPin(metric: "power.systemLoad", chargingSubstitute: "battery.power"),
        ReadoutPin(metric: "thermal.soc.max"),
        ReadoutPin(metric: "battery.percent"),
    ]

    /// `stored` with `metric` pinned: seeded from `defaults` when empty, unchanged when already
    /// present, otherwise appended; when full, the last field is replaced. Pure.
    public static func pinning(_ metric: MetricID, into stored: [ReadoutPin]) -> [ReadoutPin] {
        var fields = stored.isEmpty ? defaults : stored
        if fields.contains(where: { $0.metric == metric }) { return fields }
        if fields.count >= maxFields { fields.removeLast(fields.count - maxFields + 1) }
        fields.append(ReadoutPin(metric: metric))
        return fields
    }
}

public extension SettingKey where Value == [ReadoutPin] {
    /// `island.readout.fields`: the menu bar readout's fields in order; empty means "use the
    /// defaults". The Telemetry inspector's "Pin to menu bar readout" writes it.
    static var readoutPinnedFields: SettingKey<[ReadoutPin]> { SettingKey("island.readout.fields", default: []) }
}

/// What one wing of the Island shows while idle (spec 6.1, 11.1): a built-in glyph, nothing, or
/// any numeric metric written compactly (the Telemetry inspector's "Pin to Island").
///
/// Stored as one string so values the Island wrote before metrics existed still decode:
/// `"battery"`, `"coreBars"`, `"none"`, or `"metric:<id>"`.
public enum IslandIdleGlyph: Codable, Sendable, Hashable {
    /// A 12 pt ring filled to the charge, with a bolt while charging.
    case battery
    /// `HUDCoreBars`, compact: ten reeds, 10 pt tall.
    case coreBars
    case none
    /// One metric's value and unit, compact and padded so the wing keeps its width.
    case metric(MetricID)

    /// The built-in choices, in the order Settings lists them.
    public static let builtIn: [IslandIdleGlyph] = [.battery, .coreBars, .none]

    static let metricPrefix = "metric:"

    /// The stored string.
    public var rawValue: String {
        switch self {
        case .battery: "battery"
        case .coreBars: "coreBars"
        case .none: "none"
        case .metric(let id): Self.metricPrefix + id.rawValue
        }
    }

    /// Nil for a string no version wrote.
    public init?(rawValue: String) {
        switch rawValue {
        case "battery": self = .battery
        case "coreBars": self = .coreBars
        case "none": self = .none
        default:
            guard rawValue.hasPrefix(Self.metricPrefix) else { return nil }
            let id = rawValue.dropFirst(Self.metricPrefix.count)
            guard !id.isEmpty else { return nil }
            self = .metric(MetricID(String(id)))
        }
    }

    /// The pinned metric, if this is one.
    public var metric: MetricID? {
        if case .metric(let id) = self { return id }
        return nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let glyph = IslandIdleGlyph(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown idle glyph \(raw)")
        }
        self = glyph
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public extension SettingKey where Value == IslandIdleGlyph {
    /// `island.leftGlyph`, default the battery ring. Written by Settings > Island & Menu Bar.
    static var islandLeftGlyph: SettingKey<IslandIdleGlyph> { SettingKey("island.leftGlyph", default: .battery) }
    /// `island.rightGlyph`, default the core bars. Written by Settings > Island & Menu Bar and by
    /// the Telemetry inspector's "Pin to Island" (`.metric`); read by the Island.
    static var islandRightGlyph: SettingKey<IslandIdleGlyph> { SettingKey("island.rightGlyph", default: .coreBars) }
}
