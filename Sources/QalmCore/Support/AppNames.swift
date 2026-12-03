import AppKit
import UniformTypeIdentifiers

/// App names for bundle IDs, and the "choose apps" panel, so Settings shows "Safari" and never
/// asks anyone to type `com.apple.Safari`.
@MainActor public enum AppNames {
    public static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Asks for apps in /Applications; returns `ids` with the chosen bundle IDs appended.
    public static func pick(adding ids: [String], prompt: String, allowsMultiple: Bool = true) -> [String] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = allowsMultiple
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = prompt
        guard panel.runModal() == .OK else { return ids }
        return merged(ids, with: panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
    }

    /// `ids` followed by the `new` ones it does not already contain.
    public nonisolated static func merged(_ ids: [String], with new: [String]) -> [String] {
        var result = ids
        for id in new where !result.contains(id) { result.append(id) }
        return result
    }
}
