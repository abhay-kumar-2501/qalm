import Foundation

/// The sensing surface of a trackpad, as its driver reports it (spec 9.5: a calibration belongs
/// to one surface).
public struct TrackpadSurface: Codable, Sendable, Equatable, Hashable {
    public var isBuiltIn: Bool
    /// Sensor width and height in millimetres; 0 when the driver gave no size.
    public var widthMillimeters: Double
    public var heightMillimeters: Double

    public init(isBuiltIn: Bool, widthMillimeters: Double, heightMillimeters: Double) {
        self.isBuiltIn = isBuiltIn
        self.widthMillimeters = widthMillimeters
        self.heightMillimeters = heightMillimeters
    }

    /// `built-in trackpad, 121.9 × 74.1 mm`; the size is left out when unknown.
    public var label: String {
        let kind = isBuiltIn ? "built-in trackpad" : "external trackpad"
        guard widthMillimeters > 0, heightMillimeters > 0 else { return kind }
        return kind + String(format: ", %.1f × %.1f mm", widthMillimeters, heightMillimeters)
    }
}

public extension TrackpadForceProviding {
    var deviceFamilyID: Int? { nil }
    var surface: TrackpadSurface? { nil }
}
