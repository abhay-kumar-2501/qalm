// swift-tools-version: 6.2
import PackageDescription

/// v2 targets (spec section 3.1), one per branch of the feature taxonomy plus the sensor layer.
/// Each depends on AvionicsCore only: no feature target imports AvionicsSensors or another
/// feature target. Only the shell imports AvionicsSensors, to install the live hub.
let v2Targets = [
    "AvionicsSensors", "AvionicsIsland", "AvionicsTelemetry", "AvionicsScale", "AvionicsCapture",
    "AvionicsControl", "AvionicsTime", "AvionicsAutopilot", "AvionicsAutopilotTools", "AvionicsAutopilotUI",
    "AvionicsAutomations",
]

let package = Package(
    name: "Avionics",
    platforms: [.macOS(.v15)],
    targets: [
        // Objective-C shim: catches the NSException that NSPredicate(fromMetadataQueryString:)
        // raises on a syntax error, which Swift cannot catch.
        .target(name: "AvionicsCoreObjC"),
        .target(name: "AvionicsCore", dependencies: ["AvionicsCoreObjC"]),
        .target(name: "AvionicsLauncher",  dependencies: ["AvionicsCore"]),
        .target(name: "AvionicsClaude",    dependencies: ["AvionicsCore"]),
        .target(name: "AvionicsWindows",   dependencies: ["AvionicsCore"]),
        .target(name: "AvionicsClipboard", dependencies: ["AvionicsCore"]),
        .executableTarget(name: "Avionics", dependencies:
            ["AvionicsCore", "AvionicsLauncher", "AvionicsClaude", "AvionicsWindows", "AvionicsClipboard"]
            + v2Targets.map { .target(name: $0) }),
        .testTarget(name: "AvionicsCoreTests",      dependencies: ["AvionicsCore"]),
        .testTarget(name: "AvionicsLauncherTests",  dependencies: ["AvionicsLauncher"]),
        .testTarget(name: "AvionicsClaudeTests",    dependencies: ["AvionicsClaude"]),
        .testTarget(name: "AvionicsWindowsTests",   dependencies: ["AvionicsWindows"]),
        .testTarget(name: "AvionicsClipboardTests", dependencies: ["AvionicsClipboard"]),
    ]
    + v2Targets.map { .target(name: $0, dependencies: ["AvionicsCore"]) }
    + v2Targets.map { .testTarget(name: "\($0)Tests", dependencies: [.target(name: $0)]) },
    swiftLanguageModes: [.v6]
)
