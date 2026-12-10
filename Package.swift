// swift-tools-version: 6.2
import PackageDescription

/// v2 targets (spec section 3.1), one per branch of the feature taxonomy plus the sensor layer.
/// Each depends on QalmCore only: no feature target imports QalmSensors or another
/// feature target. Only the shell imports QalmSensors, to install the live hub.
let v2Targets = [
    "QalmSensors", "QalmIsland", "QalmTelemetry", "QalmScale", "QalmCapture",
    "QalmControl", "QalmTime", "QalmAutopilot", "QalmAutopilotTools", "QalmAutopilotUI",
    "QalmAutomations",
]

let package = Package(
    name: "qalm",
    platforms: [.macOS(.v15)],
    targets: [
        // Objective-C shim: catches the NSException that NSPredicate(fromMetadataQueryString:)
        // raises on a syntax error, which Swift cannot catch.
        .target(name: "QalmCoreObjC"),
        .target(name: "QalmCore", dependencies: ["QalmCoreObjC"]),
        .target(name: "QalmLauncher",  dependencies: ["QalmCore"]),
        .target(name: "QalmClaude",    dependencies: ["QalmCore"]),
        .target(name: "QalmWindows",   dependencies: ["QalmCore"]),
        .target(name: "QalmClipboard", dependencies: ["QalmCore"]),
        .executableTarget(name: "qalm", dependencies:
            ["QalmCore", "QalmLauncher", "QalmClaude", "QalmWindows", "QalmClipboard"]
            + v2Targets.map { .target(name: $0) }),
        .executableTarget(name: "qalm-island", dependencies: ["QalmCore", "QalmIsland", "QalmSensors", "QalmTime"]),
        .testTarget(name: "QalmCoreTests",      dependencies: ["QalmCore"]),
        .testTarget(name: "QalmLauncherTests",  dependencies: ["QalmLauncher"]),
        .testTarget(name: "QalmClaudeTests",    dependencies: ["QalmClaude"]),
        .testTarget(name: "QalmWindowsTests",   dependencies: ["QalmWindows"]),
        .testTarget(name: "QalmClipboardTests", dependencies: ["QalmClipboard"]),
        // Autopilot eval (PRD 10.1): fakes, cassettes and the runner. Test and eval only: the
        // app target above never depends on it.
        .target(name: "QalmAutopilotTestKit", dependencies: ["QalmCore", "QalmAutopilot", "QalmAutopilotTools"]),
        .executableTarget(name: "qalm-eval", dependencies: ["QalmCore", "QalmAutopilot", "QalmAutopilotTestKit"]),
        .testTarget(name: "QalmAutopilotEvalTests", dependencies: ["QalmCore", "QalmAutopilotTestKit"],
                    exclude: ["Tasks", "Fixtures"]),
    ]
    + v2Targets.map { .target(name: $0, dependencies: ["QalmCore"]) }
    + v2Targets.map { .testTarget(name: "\($0)Tests", dependencies: [.target(name: $0)]) },
    swiftLanguageModes: [.v6]
)
