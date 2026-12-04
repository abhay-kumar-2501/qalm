import Foundation

/// Keeps test processes away from the user's real qalm folder (`~/Library/Application Support/qalm`).
public enum RealDirectoryTrap {
    /// True when this process is a test run (XCTest or Swift Testing). `swift test` on Command Line
    /// Tools sets none of the XCTest markers for a Swift Testing run, so the test bundle and runner
    /// names are checked too.
    public static var isTestProcess: Bool {
        let info = ProcessInfo.processInfo
        let env = info.environment
        if env["XCTestConfigurationFilePath"] != nil || env["SWIFT_TESTING"] != nil
            || NSClassFromString("XCTestCase") != nil { return true }
        let runners = ["xctest", "swiftpm-testing-helper"]
        if runners.contains(info.processName) { return true }
        let markers = [".xctest", "PackageTests", "swiftpm-testing-helper"]
        if info.arguments.contains(where: { arg in markers.contains { arg.contains($0) } }) { return true }
        return Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
    }

    /// True when `url` is the real qalm folder or inside it (symlinks and `..` resolved).
    public static func isRealDirectory(_ url: URL) -> Bool {
        let real = SettingsStore.defaultDirectory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let target = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return target.count >= real.count && Array(target.prefix(real.count)) == real
    }

    /// True when a test process is pointing at the real qalm folder.
    public static func isTestTouchingRealDirectory(_ url: URL) -> Bool {
        isTestProcess && isRealDirectory(url)
    }

    /// Fail fast: a test that reaches the real qalm folder stops loudly instead of silently
    /// reading or writing a user's data.
    public static func trapIfTestTouchesRealDirectory(_ url: URL, file: StaticString = #fileID, line: UInt = #line) {
        if isTestTouchingRealDirectory(url) {
            preconditionFailure("A test tried to use the real qalm folder (\(url.path)). Pass a temporary directory instead.",
                                file: file, line: line)
        }
    }
}
