import Foundation

/// What two tasks may not write at once (Phase 4 §4.2). `Comparable` is the one global
/// acquisition order: app (bundle ID), site (registrable domain), folder (standardised path), the
/// AX and capture pipeline, the pasteboard.
public enum ResourceKey: Hashable, Sendable, Codable, Comparable {
    case app(String), site(String), folder(String), ax, pasteboard

    /// Equal keys, or folders where one path contains the other (on path component boundaries).
    public func overlaps(_ other: ResourceKey) -> Bool {
        guard case .folder(let a) = self, case .folder(let b) = other else { return self == other }
        let x = a.hasSuffix("/") ? a : a + "/", y = b.hasSuffix("/") ? b : b + "/"
        return x.hasPrefix(y) || y.hasPrefix(x)
    }
}

/// Readers share; one writer.
public enum LeaseMode: Sendable, Equatable { case shared, exclusive }
