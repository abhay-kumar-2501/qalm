import Foundation

/// The `display.brightnessEvents` vector: `[nits, slider %, estimated]`, estimated 1 when the
/// nits come from the slider rather than the framebuffer. Older readers use the first two.
public enum BrightnessEvent {
    public static func vector(nits: Double, slider: Double?, estimated: Bool) -> [Double] {
        guard let slider else { return [nits] }
        return [nits, slider * 100, estimated ? 1 : 0]
    }

    /// (nits, slider %, estimated) from an event or the watch's current-state value.
    public static func decode(_ value: MetricValue) -> (nits: Double, percent: Double?, estimated: Bool)? {
        if let number = value.number { return (number, nil, false) }
        guard let v = value.vector, let nits = v.first else { return nil }
        return (nits, v.count > 1 ? v[1] : nil, v.count > 2 && v[2] != 0)
    }
}
