import Foundation
import QalmCore

/// The Security probe group. Every factory here is listed in `ProbeRegistry.all`.
enum SecurityProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(SecuritySIPProbe.self) { _ in SecuritySIPProbe() },
        ProbeFactory(SecurityFileVaultProbe.self) { _ in SecurityFileVaultProbe() },
        ProbeFactory(SecurityGatekeeperProbe.self) { _ in SecurityGatekeeperProbe() },
        ProbeFactory(SecurityTimeMachineProbe.self) { _ in SecurityTimeMachineProbe() },
        ProbeFactory(SecurityFirewallProbe.self) { _ in SecurityFirewallProbe() },
        ProbeFactory(SecuritySecureBootProbe.self) { _ in SecuritySecureBootProbe() },
        ProbeFactory(SecurityXProtectProbe.self) { _ in SecurityXProtectProbe() },
        ProbeFactory(SecurityAppGrantsProbe.self) { _ in SecurityAppGrantsProbe() },
    ]
}

/// One short tool launch with the posture-page rules: read on open and refresh, cached 10 minutes.
enum SecurityCLI {
    /// A tool that exits non-zero (it needs root or is not present) returns nil: "needs admin, not read".
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 2.5) -> String? {
        CommandRunner.run(path, arguments, timeout: timeout)
    }
}

/// `csrutil status`, about 10 ms.
final class SecuritySIPProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.cli.sip"
    static let isUndocumented = false
    static let title = "System Integrity Protection"
    static let metricIDs: [MetricID] = ["security.sip"]
    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/csrutil") else { return [] }
        return [.leaf("security.sip", "System Integrity Protection", short: "SIP", unit: .none,
                      source: .commandLine("/usr/bin/csrutil status"), maxDemand: .slow)]
    }

    func sample() -> [MetricReading] {
        guard let out = SecurityCLI.run("/usr/bin/csrutil", ["status"]), let v = SecurityParsers.sip(out) else { return [] }
        return [.text("security.sip", v)]
    }
}

/// `fdesetup status`, about 50 ms. The only encryption leaf: `volumeIsEncrypted` reads false here
/// with FileVault on.
final class SecurityFileVaultProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.cli.fileVault"
    static let isUndocumented = false
    static let title = "FileVault"
    static let metricIDs: [MetricID] = ["security.fileVault"]
    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/fdesetup") else { return [] }
        return [.leaf("security.fileVault", "FileVault", short: "FV", unit: .none,
                      source: .commandLine("/usr/bin/fdesetup status"), maxDemand: .slow)]
    }

    func sample() -> [MetricReading] {
        guard let out = SecurityCLI.run("/usr/bin/fdesetup", ["status"]), let v = SecurityParsers.fileVault(out) else { return [] }
        return [.text("security.fileVault", v)]
    }
}

/// `spctl --status`, about 10 ms.
final class SecurityGatekeeperProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.cli.gatekeeper"
    static let isUndocumented = false
    static let title = "Gatekeeper"
    static let metricIDs: [MetricID] = ["security.gatekeeper"]
    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/spctl") else { return [] }
        return [.leaf("security.gatekeeper", "Gatekeeper", short: "GK", unit: .none,
                      source: .commandLine("/usr/sbin/spctl --status"), maxDemand: .slow)]
    }

    func sample() -> [MetricReading] {
        guard let out = SecurityCLI.run("/usr/sbin/spctl", ["--status"]), let v = SecurityParsers.gatekeeper(out) else { return [] }
        return [.text("security.gatekeeper", v)]
    }
}

/// `tmutil destinationinfo`, about 20 ms; "Not configured" when there is no destination.
/// `tmutil latestbackup` is not called (it can need Full Disk Access).
final class SecurityTimeMachineProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.cli.timeMachine"
    static let isUndocumented = false
    static let title = "Time Machine"
    static let metricIDs: [MetricID] = ["security.timeMachine"]
    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/tmutil") else { return [] }
        return [.leaf("security.timeMachine", "Time Machine", short: "TM", unit: .none,
                      source: .commandLine("/usr/bin/tmutil destinationinfo"), maxDemand: .slow,
                      note: "Whether a backup destination is configured; the last backup time is not read")]
    }

    func sample() -> [MetricReading] {
        guard let out = SecurityCLI.run("/usr/bin/tmutil", ["destinationinfo"]), let v = SecurityParsers.timeMachine(out) else { return [] }
        return [.text("security.timeMachine", v)]
    }
}

/// `socketfilterfw --getglobalstate` and `--getstealthmode`: verified to work without root on this
/// Mac (about 10 ms each). Two launches, each limited to 1.4 s so the probe stays inside 3 s.
final class SecurityFirewallProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.cli.firewall"
    static let isUndocumented = false
    static let title = "Firewall"
    static let metricIDs: [MetricID] = ["security.firewall", "security.firewallStealth"]
    static let tool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: Self.tool) else { return [] }
        return [
            .leaf("security.firewall", "Firewall", short: "FW", unit: .none,
                  source: .commandLine("socketfilterfw --getglobalstate"), maxDemand: .slow),
            .leaf("security.firewallStealth", "Firewall stealth mode", short: "STLH", unit: .none,
                  source: .commandLine("socketfilterfw --getstealthmode"), maxDemand: .slow),
        ]
    }

    func sample() -> [MetricReading] {
        var out: [MetricReading] = []
        if let text = SecurityCLI.run(Self.tool, ["--getglobalstate"], timeout: 1.4), let v = SecurityParsers.firewall(text) {
            out.append(.text("security.firewall", v))
        }
        if let text = SecurityCLI.run(Self.tool, ["--getstealthmode"], timeout: 1.4), let v = SecurityParsers.stealth(text) {
            out.append(.text("security.firewallStealth", v))
        }
        return out
    }
}

/// `system_profiler SPiBridgeDataType -json` (about 0.3 s). On Apple silicon it is not empty:
/// `ibridge_secure_boot` reads "Full Security"; every Intel Mac macOS 26 runs on has a T2.
/// Discovery launches nothing: the first read is the first sample (no value when the list is empty).
final class SecuritySecureBootProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.cli.secureBoot"
    static let isUndocumented = false
    static let title = "Secure Boot"
    static let metricIDs: [MetricID] = ["security.secureBoot"]
    static let tool = "/usr/sbin/system_profiler"
    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 600 }

    /// Runs a command-line tool: (path, arguments, timeout) to its output. A fake in tests.
    typealias Run = @Sendable (String, [String], TimeInterval) -> String?
    private let run: Run

    init(run: @escaping Run = { SecurityCLI.run($0, $1, timeout: $2) }) {
        self.run = run
    }

    func discover() -> [MetricDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: Self.tool) else { return [] }
        return [.leaf("security.secureBoot", "Secure Boot", short: "SB", unit: .none,
                      source: .commandLine("/usr/sbin/system_profiler SPiBridgeDataType -json"), maxDemand: .slow)]
    }

    func sample() -> [MetricReading] {
        guard let v = read() else { return [] }
        return [.text("security.secureBoot", v)]
    }

    func read() -> String? {
        guard let json = run(Self.tool, ["SPiBridgeDataType", "-json"], 2.5) else { return nil }
        return SecurityParsers.secureBoot(json)
    }
}

/// The XProtect content version from the bundle's `Info.plist`. The path is not an API (class U);
/// it is a plain file read, no process launch. 5377 on this Mac.
final class SecurityXProtectProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.cli.xprotect"
    static let isUndocumented = true
    static let title = "XProtect version"
    static let metricIDs: [MetricID] = ["security.xprotectVersion"]
    static let plist = "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist"
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        guard Self.read() != nil else { return [] }
        return [.leaf("security.xprotectVersion", "XProtect", short: "XPRO", unit: .none,
                      source: .undocumentedKey("XProtect.bundle/Contents/Info.plist CFBundleShortVersionString"),
                      maxDemand: .slow)]
    }

    func sample() -> [MetricReading] {
        guard let v = Self.read() else { return [] }
        return [.text("security.xprotectVersion", v)]
    }

    static func read() -> String? {
        guard let info = NSDictionary(contentsOfFile: plist) as? [String: Any] else { return nil }
        return SecurityParsers.xprotect(info)
    }
}
