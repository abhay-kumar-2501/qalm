import Foundation

public extension FileManager {
    /// Makes sure the folder at `url` exists, creating it and any missing parents with owner-only
    /// permissions (0700). Idempotent: an existing folder is left exactly as it is, permissions
    /// included. Throws when the path exists as a file or the folder cannot be created.
    ///
    /// The one place app data folders are created, so a target that may not create folders itself
    /// (QalmAutomations, under the isolation check) can still write its files next to
    /// `settings.json`.
    func ensureDirectory(at url: URL) throws {
        var isDirectory: ObjCBool = false
        if fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
            }
            return
        }
        try createDirectory(at: url, withIntermediateDirectories: true,
                            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))])
    }
}

public extension AppContext {
    /// `settingsDirectory` itself, or a folder inside it, created (0700) when missing.
    /// Returns the folder's URL. An absolute path or one with a `..` component is refused
    /// (`CocoaError.fileWriteInvalidFileName`): the folder must stay inside the settings directory.
    @discardableResult
    func ensureDirectory(_ relativePath: String? = nil) throws -> URL {
        if let relativePath {
            let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
            if relativePath.hasPrefix("/") || relativePath.hasPrefix("~") || components.contains("..") {
                throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: relativePath])
            }
        }
        let url = relativePath.map { settingsDirectory.appendingPathComponent($0, isDirectory: true) } ?? settingsDirectory
        try FileManager.default.ensureDirectory(at: url)
        return url
    }
}
