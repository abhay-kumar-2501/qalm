import Foundation

/// Finds the file a script command name stands for (3.7: `launcher.runScript` takes the script's
/// name, not a path). The Launcher installs itself as `AppContext.scriptResolver` while it runs, so
/// a feature that must read the script (Automations hashes it for trust) resolves the name the
/// same way the Launcher does, without knowing the Launcher.
@MainActor public protocol ScriptResolving: AnyObject {
    /// The script file for `name` (title, file name or path, from the known script folders), or
    /// nil when there is none.
    func scriptFileURL(named name: String) -> URL?
}
