import Darwin
import Foundation
import QalmCore

/// Durable writes for the task folder (PRD 4.9 rule 6). `write` replaces a file atomically: the
/// bytes go to a fixed sibling `.<name>.partial`, are fsynced, then renamed over the target and
/// the folder is fsynced, so a reader sees the old file or the new one, never a torn one. A
/// leftover `.partial` (a crash before the rename) is never read and is overwritten by the next
/// write. `append` adds a line and fsyncs it before returning. Folders are made (or tightened
/// to) 0700 and files 0600: task data is the user's alone.
enum AtomicFile {
    enum Failure: Error { case open(String), write(String), rename(String) }

    static func partialURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partial")
    }

    static func write(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.ensurePrivateDirectory(at: dir)
        let temp = partialURL(for: url)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.open(temp.path) }
        _ = fchmod(fd, 0o600)                        // a leftover .partial may be wider
        var ok = true
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count, ok {
                let n = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0 { if errno != EINTR { ok = false } } else { offset += n }
            }
        }
        if ok, fsync(fd) != 0 { ok = false }
        close(fd)
        guard ok else { throw Failure.write(temp.path) }
        guard rename(temp.path, url.path) == 0 else { throw Failure.rename(url.path) }
        syncDirectory(dir)
    }

    static func append(_ data: Data, to url: URL) {
        try? FileManager.default.ensurePrivateDirectory(at: url.deletingLastPathComponent())
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fchmod(fd, 0o600)                        // a file from before 0600 was the rule
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0 { if errno == EINTR { continue }; return }
                offset += n
            }
        }
        _ = fsync(fd)
    }

    private static func syncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        _ = fsync(fd)
        close(fd)
    }
}
