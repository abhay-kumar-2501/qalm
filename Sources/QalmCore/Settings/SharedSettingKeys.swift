import Foundation

// Setting keys that more than one target reads or writes. A key lives here once two features
// need it, so its name and type cannot drift apart. Feature-private keys stay in their target.
// Static names carry their feature prefix so they never collide with a feature's own extension.

public extension SettingKey where Value == Bool {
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
}

/// One field of the menu bar readout (spec 8.1). Encodes exactly like the Island's own field
/// type (`metric`, `format`, optional `chargingSubstitute`), so a pin written from another
/// feature is read by the readout unchanged.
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

/// The Island's idle glyphs, one metric per side of the notch (spec 6.1, 11.1). Nil: the side's default.
public struct IslandIdleGlyphs: Codable, Sendable, Equatable, Hashable {
    public var left: MetricID?
    public var right: MetricID?

    public init(left: MetricID? = nil, right: MetricID? = nil) {
        self.left = left
        self.right = right
    }
}

public extension SettingKey where Value == IslandIdleGlyphs {
    /// `island.idleGlyphs`. The Telemetry inspector's "Pin to Island idle glyph" writes `right`.
    static var islandIdleGlyphs: SettingKey<IslandIdleGlyphs> { SettingKey("island.idleGlyphs", default: IslandIdleGlyphs()) }
}
