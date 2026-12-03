import Darwin
import Foundation

/// Durable writes for the task folder (PRD 4.9 rule 6). `write` replaces a file atomically: the
/// bytes go to a fixed sibling `.<name>.partial`, are fsynced, then renamed over the target and
/// the folder is fsynced, so a reader sees the old file or the new one, never a torn one. A
/// leftover `.partial` (a crash before the rename) is never read and is overwritten by the next
/// write. `append` adds a line and fsyncs it before returning. `fullSync` uses F_FULLFSYNC, which
/// also flushes the drive's cache (plain fsync does not on macOS).
public enum AtomicFile {
    public enum Failure: Error { case open(String), write(String), rename(String), read(String) }

    public static func partialURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partial")
    }

    public static func write(_ data: Data, to url: URL, fullSync: Bool = false) throws {
        _ = try commit(data, to: url, exclusive: false, fullSync: fullSync)
    }

    /// Writes `url` only if it does not exist yet (rename with RENAME_EXCL); false if it does.
    public static func create(_ data: Data, at url: URL, fullSync: Bool = false) throws -> Bool {
        try commit(data, to: url, exclusive: true, fullSync: fullSync)
    }

    /// The file's bytes, or nil only when it does not exist; any other failure throws.
    public static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) } catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil }
        catch { throw Failure.read(url.path) }
    }

    /// Appends and syncs. A failed or short write is cut back to the old size before throwing.
    public static func append(_ data: Data, to url: URL, fullSync: Bool = false) throws {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.open(url.path) }
        defer { close(fd) }
        let size = lseek(fd, 0, SEEK_END)
        guard writeAll(fd, data) else {
            if size >= 0 { _ = ftruncate(fd, size) }
            throw Failure.write(url.path)
        }
        guard sync(fd, full: fullSync) else { throw Failure.write(url.path) }
    }

    public static func syncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        _ = fsync(fd)
        close(fd)
    }

    private static func commit(_ data: Data, to url: URL, exclusive: Bool, fullSync: Bool) throws -> Bool {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = partialURL(for: url)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.open(temp.path) }
        let ok = writeAll(fd, data) && sync(fd, full: fullSync)
        close(fd)
        guard ok else { throw Failure.write(temp.path) }
        guard renamex_np(temp.path, url.path, exclusive ? UInt32(RENAME_EXCL) : 0) == 0 else {
            let exists = errno == EEXIST
            unlink(temp.path)
            if exclusive, exists { return false }
            throw Failure.rename(url.path)
        }
        syncDirectory(dir)
        return true
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0 { if errno == EINTR { continue }; return false }
                offset += n
            }
            return true
        }
    }

    private static func sync(_ fd: Int32, full: Bool) -> Bool {
        if full, fcntl(fd, F_FULLFSYNC) == 0 { return true }
        return fsync(fd) == 0
    }
}
