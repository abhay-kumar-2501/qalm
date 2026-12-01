import CoreGraphics
import Foundation
import QalmCore

// Per-contact values the panel draws (spec 1.2, D4 and D5). Contact positions are used only to
// draw the current frame: the session keeps the latest frame's contacts and nothing older, never
// turns them into gestures, and nothing here leaves the process.

/// One touching contact as the panel shows it.
public struct ScaleContact: Sendable, Equatable, Identifiable {
    public var id: Int
    /// Normalised 0…1, origin bottom-left of the sensing surface.
    public var x: Double
    public var y: Double
    /// Raw contact pressure (roughly grams before calibration).
    public var pressure: Double
    /// Ellipse axes in millimetres and angle in radians, as the driver reports them.
    public var majorAxis: Double
    public var minorAxis: Double
    public var angle: Double

    public init(id: Int, x: Double, y: Double, pressure: Double,
                majorAxis: Double = 0, minorAxis: Double = 0, angle: Double = 0) {
        self.id = id
        self.x = x
        self.y = y
        self.pressure = pressure
        self.majorAxis = majorAxis
        self.minorAxis = minorAxis
        self.angle = angle
    }

    public init(_ contact: ForceContact) {
        self.init(id: contact.id, x: min(max(contact.x, 0), 1), y: min(max(contact.y, 0), 1),
                  pressure: max(0, contact.pressure), majorAxis: contact.majorAxis,
                  minorAxis: contact.minorAxis, angle: contact.angle)
    }

    /// This contact's force in display grams.
    public func grams(gain: Double) -> Double { pressure * gain }
}

public enum ScaleContactMath {
    /// Pressure-weighted mean position (normalised), or the plain mean when no contact presses;
    /// nil without contacts.
    public static func centerOfPressure(_ contacts: [ScaleContact]) -> CGPoint? {
        guard !contacts.isEmpty else { return nil }
        let total = contacts.reduce(0) { $0 + $1.pressure }
        if total > 1e-9 {
            let x = contacts.reduce(0) { $0 + $1.x * $1.pressure } / total
            let y = contacts.reduce(0) { $0 + $1.y * $1.pressure } / total
            return CGPoint(x: x, y: y)
        }
        let n = Double(contacts.count)
        return CGPoint(x: contacts.reduce(0) { $0 + $1.x } / n, y: contacts.reduce(0) { $0 + $1.y } / n)
    }

    /// Each contact's share of the summed pressure, 0…1, in the same order.
    public static func shares(_ contacts: [ScaleContact]) -> [Double] {
        let total = contacts.reduce(0) { $0 + $1.pressure }
        guard total > 1e-9 else { return contacts.map { _ in 0 } }
        return contacts.map { $0.pressure / total }
    }
}

/// The reading locked after `stable` held for a second (D5): what the last-stable chip, the tape
/// and the trace mark. Hold (`ScaleSession.held`) stays the manual freeze.
public struct ScaleLock: Sendable, Equatable {
    public var grams: Double
    public var plusMinus: Double?
    public var noise: Double
    public var date: Date

    public init(grams: Double, plusMinus: Double?, noise: Double, date: Date) {
        self.grams = grams
        self.plusMinus = plusMinus
        self.noise = noise
        self.date = date
    }
}
