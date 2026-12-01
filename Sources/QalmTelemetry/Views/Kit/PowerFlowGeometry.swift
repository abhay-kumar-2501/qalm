import CoreGraphics
import Foundation
import QalmCore

/// Pure geometry and flow arithmetic for `PowerFlowDiagram` (spec 4.1). Widths are physical:
/// proportional to watts on a stepped ceiling, so ribbons do not breathe with autoscaling.
public enum PowerFlowGeometry {
    /// The ceiling steps in watts.
    public static let ceilings: [Double] = [10, 20, 35, 70, 100, 140]
    /// Ribbon width in points at the ceiling (`pt per watt = 56 / ceiling`).
    public static let fullWidth: CGFloat = 56
    /// Below this a rail ribbon is a zero-flow hairline; above it a ribbon is at least 1 pt.
    public static let minimumWatts: Double = 0.02
    /// A link animates its chevrons only above this.
    public static let chevronWatts: Double = 0.2
    /// Reference height of the diagram.
    public static let height: CGFloat = 248

    /// One SoC rail on the right of the diagram.
    public struct Rail: Sendable, Equatable, Identifiable {
        public var id: MetricID
        public var label: String
        public var watts: Double
        /// The rail's descriptor range, for its 6-step level.
        public var range: ClosedRange<Double>
        public init(id: MetricID, label: String, watts: Double, range: ClosedRange<Double> = 0...10) {
            self.id = id
            self.label = label
            self.watts = watts
            self.range = range
        }
    }

    /// The readings the flows are computed from; nil is "not in the catalogue / no reading".
    public struct Readings: Sendable, Equatable {
        public var systemIn: Double?
        public var systemLoad: Double?
        /// Signed: positive while charging, negative while discharging.
        public var battery: Double?
        public var rails: [Rail]
        public init(systemIn: Double? = nil, systemLoad: Double? = nil, battery: Double? = nil, rails: [Rail] = []) {
            self.systemIn = systemIn
            self.systemLoad = systemLoad
            self.battery = battery
            self.rails = rails
        }
    }

    /// Watts on each link.
    public struct Flows: Sendable, Equatable {
        public var adapterToJunction: Double
        public var junctionToSystem: Double
        public var junctionToBattery: Double
        public var batteryToJunction: Double
        public var rails: [Double]
        /// `max(0, load − Σ rails)`; nil without a load reading or without rails.
        public var rest: Double?
    }

    /// The first ceiling step at or above the largest of `history` (absolute values) and the
    /// adapter rating; the top step when everything is above it.
    public static func ceiling(history: [Double], adapterWatts: Double? = nil) -> Double {
        var peak = history.filter(\.isFinite).map(abs).max() ?? 0
        if let adapterWatts, adapterWatts.isFinite { peak = max(peak, adapterWatts) }
        return ceilings.first { $0 >= peak } ?? ceilings[ceilings.count - 1]
    }

    /// Rest of system: what the load has beyond the measured rails, never negative.
    public static func residual(load: Double, rails: [Double]) -> Double {
        max(0, load - rails.filter(\.isFinite).reduce(0, +))
    }

    /// The watts on each link (spec 4.1 link table).
    public static func flows(_ r: Readings) -> Flows {
        let input = max(r.systemIn ?? 0, 0)
        let battery = r.battery ?? 0
        let charge = max(battery, 0)
        let discharge = max(-battery, 0)
        let fromAdapter: Double
        if let load = r.systemLoad {
            fromAdapter = input > 0 ? min(input, load) : 0
        } else {
            fromAdapter = max(input - charge, 0)
        }
        let rails = r.rails.map { max($0.watts, 0) }
        let rest = r.systemLoad.flatMap { load in rails.isEmpty ? nil : residual(load: load, rails: rails) }
        return Flows(adapterToJunction: input, junctionToSystem: fromAdapter + discharge,
                     junctionToBattery: charge, batteryToJunction: discharge, rails: rails, rest: rest)
    }

    /// Ribbon width for a flow: proportional on the ceiling, 0 at or below `minimumWatts`, at
    /// least 1 pt above it, never wider than `fullWidth`.
    public static func width(_ watts: Double, ceiling: Double) -> CGFloat {
        guard watts.isFinite, watts > minimumWatts, ceiling > 0 else { return 0 }
        return min(max(CGFloat(watts / ceiling) * fullWidth, 1), fullWidth)
    }

    /// Widths of every link, in the order of `Flows`.
    public struct Widths: Sendable, Equatable {
        public var adapterToJunction: CGFloat
        public var junctionToSystem: CGFloat
        public var junctionToBattery: CGFloat
        public var batteryToJunction: CGFloat
        public var rails: [CGFloat]
        public var rest: CGFloat
    }

    public static func widths(readings: Readings, ceiling: Double) -> Widths {
        let f = flows(readings)
        return Widths(adapterToJunction: width(f.adapterToJunction, ceiling: ceiling),
                      junctionToSystem: width(f.junctionToSystem, ceiling: ceiling),
                      junctionToBattery: width(f.junctionToBattery, ceiling: ceiling),
                      batteryToJunction: width(f.batteryToJunction, ceiling: ceiling),
                      rails: f.rails.map { width($0, ceiling: ceiling) },
                      rest: width(f.rest ?? 0, ceiling: ceiling))
    }

    // MARK: Layout

    /// Frames of the nodes for a diagram `width` points wide (spec 4.1 layout table).
    public struct Layout: Sendable, Equatable {
        public var adapter: CGRect
        public var junction: CGPoint
        public var battery: CGRect
        public var system: CGRect
        /// One row per rail plus the rest-of-system row, top to bottom.
        public var rows: [CGRect]
        public static let junctionDiameter: CGFloat = 14
        public static let flowY: CGFloat = 80
    }

    public static func layout(width: CGFloat, rowCount: Int) -> Layout {
        let w = max(width, 1)
        let rows: [CGRect]
        if rowCount > 0 {
            let pitch = (240 - 8) / CGFloat(max(rowCount, 8))
            let block = pitch * CGFloat(rowCount)
            let top = 8 + ((240 - 8) - block) / 2
            rows = (0..<rowCount).map { i in
                CGRect(x: w * 0.70, y: top + CGFloat(i) * pitch, width: w * 0.30, height: min(26, pitch - 2))
            }
        } else {
            rows = []
        }
        return Layout(adapter: CGRect(x: 0, y: 44, width: w * 0.19, height: 72),
                      junction: CGPoint(x: w * 0.34, y: Layout.flowY),
                      battery: CGRect(x: w * 0.24, y: 150, width: w * 0.20, height: 86),
                      system: CGRect(x: w * 0.50, y: 44, width: w * 0.16, height: 72),
                      rows: rows)
    }

    /// Stacks ribbon widths along a node edge, centred on `center`: the (top, bottom) of each.
    public static func stack(_ widths: [CGFloat], center: CGFloat, gap: CGFloat = 1) -> [(top: CGFloat, bottom: CGFloat)] {
        let total = widths.reduce(0, +) + gap * CGFloat(max(widths.count - 1, 0))
        var y = center - total / 2
        return widths.map { w in
            defer { y += w + gap }
            return (y, y + w)
        }
    }

    /// The four corners of a horizontal ribbon with cubic sides: from x0 (band top0…bottom0) to
    /// x1 (band top1…bottom1). Control points sit at the horizontal midpoint.
    public static func ribbonControlX(_ x0: CGFloat, _ x1: CGFloat) -> CGFloat { (x0 + x1) / 2 }
}
