import Foundation

/// Keeps test processes away from the user's real qalm folder (`~/Library/Application Support/qalm`).
public enum RealDirectoryTrap {
    /// True when this process is a test run (XCTest or Swift Testing).
    public static var isTestProcess: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["SWIFT_TESTING"] != nil
            || NSClassFromString("XCTestCase") != nil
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
