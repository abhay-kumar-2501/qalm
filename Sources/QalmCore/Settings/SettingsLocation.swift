import Foundation

/// Which settings folder an app build uses. Only the production bundle id ever uses the real
/// folder (`~/Library/Application Support/qalm`). Any other build, a review or measurement bundle
/// or an unbundled `swift run`, gets a folder of its own, so it can never read or change the
/// owner's settings: `QALM_SETTINGS_DIR` when set, else `Application Support/<bundle id>`.
public enum SettingsLocation {
    /// The installed app's bundle id (both the full and the Island-only app).
    public static let productionBundleID = "dev.qalm.qalm"
    /// The override, honoured only for a non-production bundle id.
    public static let overrideVariable = "QALM_SETTINGS_DIR"
    /// The folder name used when there is no bundle id at all (a bare executable).
    public static let unbundledFolder = "qalm-unbundled"

    /// - Parameters:
    ///   - bundleID: `Bundle.main.bundleIdentifier`.
    ///   - environment: the process environment. An empty or whitespace-only override counts as unset.
    ///   - applicationSupport: `~/Library/Application Support` (tests pass a temporary folder).
    public static func directory(bundleID: String?, environment: [String: String],
                                 applicationSupport: URL = defaultApplicationSupport) -> URL {
        if bundleID == productionBundleID {
            return applicationSupport.appendingPathComponent("qalm", isDirectory: true)
        }
        let override = environment[overrideVariable]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let id = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let folder = id.isEmpty || id.contains("/") || id.hasPrefix(".") ? unbundledFolder : id
        return applicationSupport.appendingPathComponent(folder, isDirectory: true)
    }

    public static var defaultApplicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
}
