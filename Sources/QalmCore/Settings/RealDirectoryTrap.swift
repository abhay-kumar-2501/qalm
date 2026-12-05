import Foundation

/// Keeps test processes away from the user's real qalm folder (`~/Library/Application Support/qalm`).
public enum RealDirectoryTrap {
    /// True when this process is a test run (XCTest or Swift Testing). `swift test` on Command Line
    /// Tools sets none of the XCTest markers for a Swift Testing run, so the runner name, the
    /// arguments after the executable, and loaded test bundles are checked too. Worked out once.
    public static let isTestProcess: Bool = {
        let info = ProcessInfo.processInfo
        return looksLikeTestProcess(environment: info.environment, processName: info.processName,
                                    arguments: info.arguments, bundlePaths: Bundle.allBundles.map(\.bundlePath),
                                    hasXCTestCase: NSClassFromString("XCTestCase") != nil)
    }()

    /// The decision behind `isTestProcess`, with its inputs passed in. Only the arguments after the
    /// executable are looked at, and only by exact name or `.xctest` suffix, so an app that merely
    /// lives under a folder called `PackageTests` is never mistaken for a test run.
    static func looksLikeTestProcess(environment: [String: String], processName: String, arguments: [String],
                                     bundlePaths: [String], hasXCTestCase: Bool) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil || environment["SWIFT_TESTING"] != nil || hasXCTestCase { return true }
        let runners = ["xctest", "swiftpm-testing-helper"]
        if runners.contains(processName) { return true }
        let isRunnerArgument: (String) -> Bool = { arg in
            arg.hasSuffix(".xctest") || runners.contains((arg as NSString).lastPathComponent)
        }
        if arguments.dropFirst().contains(where: isRunnerArgument) { return true }
        return bundlePaths.contains { $0.hasSuffix(".xctest") }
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
