import Foundation

/// Pure parsers for the one-line outputs of the macOS security tools, tested with text captured on
/// this Mac. Each returns nil when the output is not recognisable (the leaf then stays stale).
enum SecurityParsers {
    /// `csrutil status`: "System Integrity Protection status: enabled." -> "Enabled".
    /// A partial configuration ("enabled (Custom Configuration).") -> "Enabled (custom configuration)".
    static func sip(_ output: String) -> String? {
        let line = firstLine(output).lowercased()
        guard line.contains("system integrity protection") else { return nil }
        if line.contains("custom configuration") {
            if line.contains("disabled") { return "Disabled (custom configuration)" }
            return line.contains("enabled") ? "Enabled (custom configuration)" : "Custom configuration"
        }
        if line.contains("disabled") { return "Disabled" }
        if line.contains("enabled") { return "Enabled" }
        return nil
    }

    /// `fdesetup status`: "FileVault is On." / "FileVault is Off." Progress lines are kept:
    /// "FileVault is On.\nEncryption in progress: ..." -> "On (encryption in progress)".
    static func fileVault(_ output: String) -> String? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first, first.hasPrefix("FileVault is ") else { return nil }
        let state = first.dropFirst("FileVault is ".count).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let rest = lines.dropFirst().joined(separator: " ").lowercased()
        if rest.contains("encryption in progress") { return "\(state) (encryption in progress)" }
        if rest.contains("decryption in progress") { return "\(state) (decryption in progress)" }
        return state.isEmpty ? nil : state
    }

    /// `spctl --status`: "assessments enabled" -> "Enabled", "assessments disabled" -> "Disabled".
    static func gatekeeper(_ output: String) -> String? {
        let line = firstLine(output).lowercased()
        if line.contains("assessments enabled") { return "Enabled" }
        if line.contains("assessments disabled") { return "Disabled" }
        return nil
    }

    /// `tmutil destinationinfo`: "tmutil: No destinations configured." -> "Not configured";
    /// otherwise the number of "Name :" blocks -> "1 destination" / "2 destinations".
    /// Destination names are not shown (a disk name can contain the owner's name).
    static func timeMachine(_ output: String) -> String? {
        if output.lowercased().contains("no destinations configured") { return "Not configured" }
        let count = output.split(whereSeparator: \.isNewline).filter {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("Name") && $0.contains(":")
        }.count
        guard count > 0 else { return nil }
        return "\(count) destination\(count == 1 ? "" : "s")"
    }

    /// `socketfilterfw --getglobalstate`: "Firewall is disabled. (State = 0)" -> "Off";
    /// "(State = 1)" -> "On"; "(State = 2)" -> "On (block all incoming)".
    static func firewall(_ output: String) -> String? {
        let line = firstLine(output).lowercased()
        if line.contains("state = 2") { return "On (block all incoming)" }
        if line.contains("state = 1") || line.contains("is enabled") { return "On" }
        if line.contains("state = 0") || line.contains("is disabled") { return "Off" }
        return nil
    }

    /// `socketfilterfw --getstealthmode`: "Firewall stealth mode is off" / "... is on".
    static func stealth(_ output: String) -> String? {
        let line = firstLine(output).lowercased()
        guard line.contains("stealth mode") else { return nil }
        if line.hasSuffix(" off") || line.contains("is off") || line.contains("disabled") { return "Off" }
        if line.hasSuffix(" on") || line.contains("is on") || line.contains("enabled") { return "On" }
        return nil
    }

    /// XProtect bundle `Info.plist`: `CFBundleShortVersionString` ("5377") is the content version;
    /// `CFBundleVersion` is a constant "1" and is not shown.
    static func xprotect(_ info: [String: Any]) -> String? {
        guard let v = info["CFBundleShortVersionString"] as? String, !v.isEmpty else { return nil }
        return "Version \(v)"
    }

    /// `system_profiler SPiBridgeDataType -json`: the `ibridge_secure_boot` field ("Full Security").
    /// Intel Macs without a T2 chip return an empty list: nil.
    static func secureBoot(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["SPiBridgeDataType"] as? [[String: Any]] else { return nil }
        for item in items {
            if let level = item["ibridge_secure_boot"] as? String, !level.isEmpty { return level }
        }
        return nil
    }

    private static func firstLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }
}
