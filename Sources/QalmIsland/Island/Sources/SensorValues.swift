import Foundation
import QalmCore

/// Tolerant reads of sensor values. QalmSensors (owner A) owns the probes; the shapes below are
/// what its probes deliver today, with fallbacks so a change of shape degrades quietly:
///
/// - Percentages (`battery.percent`, `audio.output.volume`) are `.number` 0...100 (unit
///   `.percent`). A `.ratio` unit is scaled by 100; with no descriptor, a value of at most 1 is
///   taken as a ratio.
/// - Flags (`battery.isCharging`, `audio.input.inUse`, `camera.inUse`, `audio.output.muted`)
///   are `.flag`; `.number` (non-zero is true) and `.text` ("true", "yes", "on", "1") also work.
/// - `power.source` is `.text` "AC", "Battery", "UPS" or "Unknown"; a `.flag` true or
///   `.number` 1 means external power.
/// - Names (`audio.output.device`, `audio.output.transport`, `power.adapter.name`) are `.text`.
/// - `bluetooth.connectEvents` is `.text` "connected: <name>" or "disconnected: <name>".
/// - `bluetooth.device.battery` is `.text` "<name>: 82%; <name>: L 89% · R 93% · case 8%" or "None".
/// - `audio.clients` is `.text` "<bundle id> (in, out) · <bundle id> (out)" or "None".
/// - `system.focus` (unverified, open point 5) may be `.flag`, `.number` or `.text` (the Focus
///   name; empty, "None", "Off" mean no Focus).
enum SensorValues {
    static func number(_ value: MetricValue?) -> Double? {
        switch value {
        case .number(let v): return v.isFinite ? v : nil
        case .vector(let v): return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        case .flag(let on): return on ? 1 : 0
        case .text(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        case nil: return nil
        }
    }

    static func flag(_ value: MetricValue?) -> Bool? {
        switch value {
        case .flag(let on): return on
        case .number(let v): return v != 0
        case .text(let s):
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "on", "1": return true
            case "false", "no", "off", "0", "": return false
            default: return nil
            }
        case .vector, nil: return nil
        }
    }

    static func text(_ value: MetricValue?) -> String? {
        switch value {
        case .text(let s):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .number(let v): return HUDFormat.value(v, unit: .none)
        case .flag(let on): return on ? "ON" : "OFF"
        case .vector, nil: return nil
        }
    }

    /// 0...100.
    static func percent(_ value: MetricValue?, unit: MetricUnit?) -> Double? {
        guard let v = number(value) else { return nil }
        let percent: Double
        switch unit {
        case .ratio?: percent = v * 100
        case .percent?: percent = v
        default: percent = v <= 1 ? v * 100 : v
        }
        return min(max(percent, 0), 100)
    }

    /// External power (AC or UPS) from `power.source`.
    static func isExternalPower(_ value: MetricValue?) -> Bool? {
        switch value {
        case .text(let s):
            let lower = s.lowercased()
            if lower.contains("batt") { return false }
            if lower == "ac" || lower.contains("ac power") || lower.contains("adapter") || lower == "ups"
                || lower.contains("external") { return true }
            return nil
        case .flag(let on): return on
        case .number(let v): return v != 0
        case .vector, nil: return nil
        }
    }

    enum BluetoothEvent: Equatable {
        case connected(String)
        case disconnected(String)
    }

    static func bluetoothEvent(_ value: MetricValue?) -> BluetoothEvent? {
        guard let text = text(value) else { return nil }
        let lower = text.lowercased()
        func name(after prefix: String) -> String {
            String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        if lower.hasPrefix("disconnected:") { return .disconnected(name(after: "disconnected:")) }
        if lower.hasPrefix("connected:") { return .connected(name(after: "connected:")) }
        return .connected(text)
    }

    /// Battery levels of one Bluetooth device, from `bluetooth.device.battery`.
    struct BluetoothBattery: Equatable {
        var main: Int?
        var left: Int?
        var right: Int?
        var caseLevel: Int?

        /// One number for the collapsed readout: the device's own level, else the lower bud.
        var summary: Int? { main ?? [left, right].compactMap { $0 }.min() }
    }

    static func bluetoothBattery(_ value: MetricValue?, device: String) -> BluetoothBattery? {
        guard let text = text(value), text.lowercased() != "none" else { return nil }
        for entry in text.components(separatedBy: ";") {
            let parts = entry.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0].caseInsensitiveCompare(device) == .orderedSame else { continue }
            var battery = BluetoothBattery()
            for level in parts[1].components(separatedBy: "·") {
                let token = level.trimmingCharacters(in: .whitespaces).lowercased()
                let digits = Int(token.filter(\.isNumber))
                if token.hasPrefix("l ") { battery.left = digits }
                else if token.hasPrefix("r ") { battery.right = digits }
                else if token.hasPrefix("case") { battery.caseLevel = digits }
                else { battery.main = digits }
            }
            return battery
        }
        return nil
    }

    /// Bundle IDs using the microphone, from `audio.clients`.
    static func inputClients(_ value: MetricValue?) -> [String] {
        guard let text = text(value), text.lowercased() != "none" else { return [] }
        return text.components(separatedBy: "·").compactMap { entry in
            let trimmed = entry.trimmingCharacters(in: .whitespaces)
            guard let open = trimmed.firstIndex(of: "(") else { return nil }
            let roles = trimmed[open...].lowercased()
            guard roles.contains("in") else { return nil }
            let id = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            return id.isEmpty ? nil : id
        }
    }

    /// Focus state from `system.focus`: on or off, and its name when the value carries one.
    static func focus(_ value: MetricValue?) -> (active: Bool, name: String?)? {
        switch value {
        case .text(let s):
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            switch trimmed.lowercased() {
            case "", "none", "off", "false", "0": return (false, nil)
            case "on", "true", "1": return (true, nil)
            default: return (true, trimmed)
            }
        case .flag(let on): return (on, nil)
        case .number(let v): return (v != 0, nil)
        case .vector, nil: return nil
        }
    }

    /// `battery.timeRemaining` as the Island shows it.
    enum TimeRemaining: Equatable {
        /// Seconds to full while charging, remaining on battery.
        case known(TimeInterval)
        /// macOS is still estimating, or the value predates the last charging change.
        case estimating
        /// No reading at all (no battery, or the hub lacks the leaf).
        case unknown
    }

    /// The time remaining from its reading. The probe emits it with every power event (seconds,
    /// or text while macOS estimates); a value older than the latest `battery.isCharging`
    /// reading belongs to the other direction (the old time to empty after plugging in) and is
    /// dropped as estimating, never shown.
    static func timeRemaining(_ reading: MetricReading?, chargingReading: MetricReading?) -> TimeRemaining {
        guard let reading else { return .unknown }
        if let charging = chargingReading, reading.date < charging.date { return .estimating }
        guard case .number(let seconds) = reading.value, seconds.isFinite, seconds > 0 else { return .estimating }
        return .known(seconds)
    }

    /// `name` cut to `limit` characters for a collapsed readout.
    static func truncated(_ name: String, to limit: Int) -> String {
        name.count <= limit ? name : String(name.prefix(limit))
    }
}
