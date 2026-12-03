import Foundation

/// The one deletion an Autopilot target may make (M2, allowlisted by name in
/// scripts/check-isolation.sh): an expired task folder of the audit log, so old logs are really
/// gone instead of sitting in the Trash. Nothing else may call `removeItem` in Autopilot code.
public enum TaskFolderRemoval {
    public struct Refused: Error, Equatable { public let path: String }

    /// Removes `url` only when it is a direct child of `root` (both standardized, symlinks
    /// resolved) whose name is a task ID (a UUID). A symlink there is unlinked, never followed;
    /// anything else that is not a real folder is refused.
    public static func remove(_ url: URL, root: URL) throws {
        let name = url.standardizedFileURL.lastPathComponent
        let parent = url.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
        guard UUID(uuidString: name) != nil,
              parent.path == root.standardizedFileURL.resolvingSymlinksInPath().path else { throw Refused(path: url.path) }
        let target = parent.appendingPathComponent(name)
        var info = stat()
        guard lstat(target.path, &info) == 0 else { throw Refused(path: url.path) }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFLNK else { throw Refused(path: url.path) }
        try FileManager.default.removeItem(at: target)   // on a symlink: the link itself
    }
}
