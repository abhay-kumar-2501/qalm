import Foundation
import QalmCore

/// Bluetooth controller, connected devices and their batteries from
/// `/usr/sbin/system_profiler SPBluetoothDataType -json` (spec 4.5 "Bluetooth", command line, no
/// permission). IOBluetooth is never touched: without the Info.plist key macOS kills the process.
/// Serial numbers and addresses in the JSON are never read. Discovery launches nothing (about a
/// second of `system_profiler` would otherwise run at every launch): the first read is the first
/// sample, and a Mac without a controller simply never gets a value.
final class BluetoothProbe: SensorProbe, @unchecked Sendable {
    static let id = "bluetooth.profiler"
    static let isUndocumented = false
    static let title = "Bluetooth controller, devices and batteries (system_profiler)"
    static let metricIDs: [MetricID] = ["bluetooth.controller", "bluetooth.devices", "bluetooth.device.battery"]

    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 60 }

    static let tool = "/usr/sbin/system_profiler"
    private static let arguments = ["SPBluetoothDataType", "-json"]

    /// Runs a command-line tool: (path, arguments, timeout) to its output. A fake in tests.
    typealias Run = @Sendable (String, [String], TimeInterval) -> String?
    private let run: Run

    init(run: @escaping Run = { CommandRunner.run($0, $1, timeout: $2) }) {
        self.run = run
    }

    // MARK: Model

    struct Device: Equatable {
        var name: String
        var kind: String?
        var main: Int?
        var left: Int?
        var right: Int?
        var caseLevel: Int?
        var hasBattery: Bool { main != nil || left != nil || right != nil || caseLevel != nil }
    }

    struct Snapshot: Equatable {
        var isOn: Bool
        var chipset: String?
        var firmware: String?
        var devices: [Device]
    }

    // MARK: Probe

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: Self.tool) else { return [] }
        let src = MetricSource.commandLine("/usr/sbin/system_profiler SPBluetoothDataType -json")
        return [
            .leaf("bluetooth.controller", "Bluetooth controller", short: "BT", unit: .none, source: src, maxDemand: .slow),
            .leaf("bluetooth.devices", "Connected Bluetooth devices", short: "BTD", unit: .none, source: src, maxDemand: .slow,
                  identifying: true, note: "Device names can contain the owner's name"),
            .leaf("bluetooth.device.battery", "Bluetooth device batteries", short: "BTB", unit: .none, source: src, maxDemand: .slow,
                  identifying: true, note: "Main, or left, right and case for earbuds. Refreshed once a minute"),
        ]
    }

    func sample() -> [MetricReading] {
        guard let current = snapshot() else { return [] }
        return Self.readings(current)
    }

    func snapshot() -> Snapshot? {
        guard let text = run(Self.tool, Self.arguments, 3) else { return nil }
        return Self.parse(Data(text.utf8))
    }

    // MARK: Pure parsing

    /// Parses the profiler JSON. nil when it is not the expected shape or has no controller.
    static func parse(_ data: Data) -> Snapshot? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let top = (root["SPBluetoothDataType"] as? [[String: Any]])?.first,
              let controller = top["controller_properties"] as? [String: Any] else { return nil }
        let isOn = (controller["controller_state"] as? String) == "attrib_on"
        var devices: [Device] = []
        for entry in top["device_connected"] as? [[String: Any]] ?? [] {
            for (name, value) in entry {
                guard let props = value as? [String: Any] else { continue }
                devices.append(Device(
                    name: name,
                    kind: props["device_minorType"] as? String,
                    main: percent(props["device_batteryLevelMain"]),
                    left: percent(props["device_batteryLevelLeft"]),
                    right: percent(props["device_batteryLevelRight"]),
                    caseLevel: percent(props["device_batteryLevelCase"])))
            }
        }
        devices.sort { $0.name < $1.name }
        return Snapshot(isOn: isOn, chipset: controller["controller_chipset"] as? String,
                        firmware: controller["controller_firmwareVersion"] as? String, devices: devices)
    }

    /// "89%" to 89. nil for anything else, and for values over 100.
    static func percent(_ value: Any?) -> Int? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), text.hasSuffix("%"),
              let n = Int(text.dropLast().trimmingCharacters(in: .whitespaces)), (0...100).contains(n) else { return nil }
        return n
    }

    static func controllerText(_ s: Snapshot) -> String {
        ([s.isOn ? "On" : "Off", s.chipset, s.firmware.map { "fw \($0)" }] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }

    static func devicesText(_ s: Snapshot) -> String {
        guard !s.devices.isEmpty else { return "None" }
        return s.devices.map { d in d.kind.map { "\(d.name) (\($0))" } ?? d.name }.joined(separator: ", ")
    }

    /// "AirPods: L 63% · R 61% · case 8%; Keyboard: 80%"; "None" when no connected device reports one.
    static func batteryText(_ s: Snapshot) -> String {
        let parts = s.devices.filter(\.hasBattery).map { d -> String in
            var levels: [String] = []
            if let v = d.main { levels.append("\(v)%") }
            if let v = d.left { levels.append("L \(v)%") }
            if let v = d.right { levels.append("R \(v)%") }
            if let v = d.caseLevel { levels.append("case \(v)%") }
            return "\(d.name): \(levels.joined(separator: " · "))"
        }
        return parts.isEmpty ? "None" : parts.joined(separator: "; ")
    }

    static func readings(_ s: Snapshot, at now: Date = Date()) -> [MetricReading] {
        [.text("bluetooth.controller", controllerText(s), at: now),
         .text("bluetooth.devices", devicesText(s), at: now),
         .text("bluetooth.device.battery", batteryText(s), at: now)]
    }
}
