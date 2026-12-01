import Foundation
import QalmCore

/// The inspector's "Pin to menu bar" and "Pin to Island" (spec 7.3): pure rules over the two
/// shared settings, `island.readout.fields` and `island.rightGlyph`. The Island reads both.
public enum TelemetryPins {
    /// Only numbers can sit in the readout or as an idle glyph (spec 8.1: "any numeric metric").
    public static func canPin(_ descriptor: MetricDescriptor, latest: MetricReading?) -> Bool {
        switch latest?.value {
        case .number: true
        case .vector, .text, .flag: false
        case nil: descriptor.unit != .none
        }
    }

    /// The fields the readout shows: the stored list, or the defaults while it is empty.
    public static func effectiveFields(_ stored: [ReadoutPin]) -> [ReadoutPin] {
        stored.isEmpty ? ReadoutPin.defaults : stored
    }

    public static func isPinnedToReadout(_ id: MetricID, stored: [ReadoutPin]) -> Bool {
        effectiveFields(stored).contains { $0.metric == id }
    }

    /// Pins `id` (seeding the defaults, replacing the last field when full) or, when it is already
    /// shown, unpins it. An empty list means "the defaults", so unpinning the only field left
    /// returns the readout to its defaults (switching the readout off is the Island pane's job).
    public static func togglingReadout(_ id: MetricID, stored: [ReadoutPin]) -> [ReadoutPin] {
        guard isPinnedToReadout(id, stored: stored) else { return ReadoutPin.pinning(id, into: stored) }
        return effectiveFields(stored).filter { $0.metric != id }
    }

    public static func isPinnedToIsland(_ id: MetricID, right: IslandIdleGlyph) -> Bool {
        right == .metric(id)
    }

    /// Pin makes the metric the right idle glyph (the left keeps its choice); pinning it again
    /// restores the right side's default (the core bars).
    public static func togglingIsland(_ id: MetricID, right: IslandIdleGlyph) -> IslandIdleGlyph {
        isPinnedToIsland(id, right: right) ? SettingKey<IslandIdleGlyph>.islandRightGlyph.defaultValue : .metric(id)
    }
}
