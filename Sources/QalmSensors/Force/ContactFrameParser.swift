import Foundation
import QalmCore

/// Byte layout of one MultitouchSupport contact (`MTTouch` in OpenMultitouchSupport, the wrapper
/// TrackWeight forks). Reverse-engineered and OS-dependent, so every offset lives in this table.
///
/// ```
///  0 Int32  frame            8 Double timestamp       16 Int32 identifier   20 Int32 state
/// 24 Int32  fingerID        28 Int32  handID          32 Float x, 36 y (normalised 0…1)
/// 40 Float  velocity x, y   48 Float  zTotal          52 Float pressure (≈ grams)
/// 56 Float  angle (rad)     60 Float  major axis      64 Float minor axis
/// 68 Float  absolute x, y, velocity x, y (mm)         84, 88 Int32 unknown  92 Float zDensity
/// ```
/// Verified on macOS 26.5.2 (25F84) with `tools/probes/force_frames.swift` and a finger on the pad:
/// consecutive `frame` numbers, `state` 1→3→4, `fingerID` 2 (index), positions inside 0…1,
/// angle π/2, axes ≈ 8 mm and an integer `pressure` that rose 0, 1, 6, 9 … 58 as the finger landed,
/// at a frame every 8 ms (125 Hz). That the pressure is grams is TrackWeight's claim, not verified here.
struct ContactLayout: Sendable, Equatable {
    var stride: Int
    var frameOffset: Int
    var timestampOffset: Int
    var identifierOffset: Int
    var stateOffset: Int
    var fingerOffset: Int
    var positionXOffset: Int
    var positionYOffset: Int
    var zTotalOffset: Int
    var pressureOffset: Int
    var densityOffset: Int
    var angleOffset: Int
    var majorAxisOffset: Int
    var minorAxisOffset: Int

    /// macOS 14 through 26 on Apple silicon: a 96-byte stride.
    static let mtTouch96 = ContactLayout(stride: 96, frameOffset: 0, timestampOffset: 8, identifierOffset: 16,
                                         stateOffset: 20, fingerOffset: 24, positionXOffset: 32, positionYOffset: 36,
                                         zTotalOffset: 48, pressureOffset: 52, densityOffset: 92,
                                         angleOffset: 56, majorAxisOffset: 60, minorAxisOffset: 64)

    /// The layout for a macOS major version, or nil when the layout is unknown there. The stride
    /// is read by the frame callback before any check can run, so a wrong one would crash: an
    /// unknown major keeps the force stream off until this table is extended (spec 4.4).
    static func forOS(major: Int) -> ContactLayout? {
        (14...26).contains(major) ? .mtTouch96 : nil
    }
}

/// One contact read from the raw bytes.
struct ContactSample: Sendable, Equatable {
    var state: Int32
    var pressure: Double
    var zTotal: Double
    var id: Int32 = 0
    /// Normalised position as read (the range check allows -1…2; `parse` clamps to 0…1).
    var x: Double = 0
    var y: Double = 0
    /// Radians; 0 when the field is not finite.
    var angle: Double = 0
    /// Millimetres, 0…`ContactFrameParser.maxAxisMillimeters`; 0 when the field is not finite.
    var major: Double = 0
    var minor: Double = 0
}

/// Turns one contact frame (raw `MTTouch` bytes) into a `ForceFrame`. Pure, so it is unit-tested
/// with recorded bytes; it runs on MultitouchSupport's thread inside the C callback.
enum ContactFrameParser {
    /// `ForceFrame.grams` is the summed contact pressure: TrackWeight's README says it arrives in
    /// roughly grams and spec 9.5 starts the calibration gain at 1.0. Uncalibrated and unverified
    /// against known masses (owner D's day-1 spike); set false to publish only `normalized`.
    static let reportsGrams = true
    /// `normalized` = summed pressure ÷ this, clamped to 0…1. 500 g is the most spec 9.6 ever
    /// allows on the pad; the sensor's real saturation point is not measured yet.
    static let fullScale = 500.0
    /// More contacts than this in one frame means the layout or the count is wrong.
    static let maxContacts = 32
    /// One contact above this is implausible (a deep click is a few hundred grams); its pressure
    /// is clamped to this value.
    static let maxContactPressure = 2000.0
    /// Ellipse axes are clamped to this (the whole pad is about 120 mm wide). The axes and angle
    /// only draw the contact, so an odd value is clamped rather than dropping the frame.
    static let maxAxisMillimeters = 100.0

    /// MTTouchState: 0 not tracking, 1 starting, 2 hovering, 3 making, 4 touching, 5 breaking,
    /// 6 lingering, 7 leaving. Making, touching and breaking are on the pad (presence).
    static func isTouching(_ state: Int32) -> Bool { (3...5).contains(state) }

    /// Only a settled contact (state 4) carries weight: pressure while a finger is making or
    /// breaking contact ramps up and down and would spike the sum.
    static func isSettled(_ state: Int32) -> Bool { state == 4 }

    /// The contacts in `bytes`, or nil when any value is outside what the layout allows (a sign
    /// that the layout is wrong on this OS). A pressure above `maxContactPressure` is clamped.
    static func contacts(_ bytes: UnsafeRawBufferPointer, count: Int, layout: ContactLayout) -> [ContactSample]? {
        guard count >= 0, count <= maxContacts, bytes.count >= count * layout.stride else { return nil }
        guard count > 0, let base = bytes.baseAddress else { return count == 0 ? [] : nil }
        var result: [ContactSample] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let contact = base + index * layout.stride
            let state = contact.loadUnaligned(fromByteOffset: layout.stateOffset, as: Int32.self)
            let pressure = Double(contact.loadUnaligned(fromByteOffset: layout.pressureOffset, as: Float.self))
            let zTotal = Double(contact.loadUnaligned(fromByteOffset: layout.zTotalOffset, as: Float.self))
            let x = Double(contact.loadUnaligned(fromByteOffset: layout.positionXOffset, as: Float.self))
            let y = Double(contact.loadUnaligned(fromByteOffset: layout.positionYOffset, as: Float.self))
            guard (0...7).contains(state),
                  pressure.isFinite, pressure >= 0,
                  zTotal.isFinite, zTotal >= 0,
                  x.isFinite, y.isFinite, (-1...2).contains(x), (-1...2).contains(y) else { return nil }
            let id = contact.loadUnaligned(fromByteOffset: layout.identifierOffset, as: Int32.self)
            let angle = Double(contact.loadUnaligned(fromByteOffset: layout.angleOffset, as: Float.self))
            let major = Double(contact.loadUnaligned(fromByteOffset: layout.majorAxisOffset, as: Float.self))
            let minor = Double(contact.loadUnaligned(fromByteOffset: layout.minorAxisOffset, as: Float.self))
            // One large pressure is clamped, not a reason to drop the frame (a dropped frame looks
            // like a lift-off to the scale).
            result.append(ContactSample(state: state, pressure: min(pressure, maxContactPressure), zTotal: zTotal, id: id, x: x, y: y,
                                        angle: angle.isFinite ? angle : 0,
                                        major: axis(major), minor: axis(minor)))
        }
        return result
    }

    static func axis(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), maxAxisMillimeters) : 0
    }

    /// The frame, or nil when it must be dropped (bad count, NaN, negative or implausible values,
    /// a bad timestamp). A frame with no touching contact is kept: it says the finger lifted.
    /// `grams` and `normalized` sum the pressure of settled contacts (state 4) only; `contacts`
    /// and `touches` include states 3...5 (making, touching, breaking) for presence.
    static func parse(_ bytes: UnsafeRawBufferPointer, count: Int, timestamp: Double,
                      layout: ContactLayout) -> ForceFrame? {
        guard timestamp.isFinite, timestamp >= 0,
              let contacts = contacts(bytes, count: count, layout: layout) else { return nil }
        let touching = contacts.filter { isTouching($0.state) }
        let sum = touching.filter { isSettled($0.state) }.reduce(0) { $0 + $1.pressure }
        return ForceFrame(grams: reportsGrams ? sum : nil,
                          normalized: min(max(sum / fullScale, 0), 1),
                          contacts: touching.count,
                          timestamp: timestamp,
                          touches: touching.map(touch))
    }

    /// A touching contact for the panel's diagram: position clamped to 0…1. Read-only; nothing
    /// is kept beyond the frame.
    static func touch(_ sample: ContactSample) -> ForceContact {
        ForceContact(id: Int(sample.id), x: min(max(sample.x, 0), 1), y: min(max(sample.y, 0), 1),
                     pressure: sample.pressure, majorAxis: sample.major, minorAxis: sample.minor,
                     angle: sample.angle)
    }
}
