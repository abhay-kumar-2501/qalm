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
        .target(name: "QalmCore", dependencies: ["QalmCoreObjC", "QalmInferenceProtocol"]),
        .target(name: "QalmLauncher",  dependencies: ["QalmCore"]),
        .target(name: "QalmClaude",    dependencies: ["QalmCore"]),
        .target(name: "QalmWindows",   dependencies: ["QalmCore"]),
        .target(name: "QalmClipboard", dependencies: ["QalmCore"]),
        .executableTarget(name: "qalm", dependencies:
            ["QalmCore", "QalmLauncher", "QalmClaude", "QalmWindows", "QalmClipboard"]
            + v2Targets.map { .target(name: $0) }),
        .testTarget(name: "QalmCoreTests",      dependencies: ["QalmCore", "QalmInferenceProtocol", "QalmInferenceService"]),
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
        // On-device inference (ONDEVICE-AGENT-PRD 4.9, OD3). llama.cpp is pinned by URL and checksum
        // and is linked ONLY by the sandboxed XPC service `qalm-inference`; build-app.sh fails the
        // build if the qalm app binary links it. QalmInferenceProtocol (no dependencies) is what the
        // app ships: the XPC protocol, the Codable messages and the request caps. QalmInferenceService
        // (the engine-agnostic request handler, work thread and process lifetime) is service-side
        // only: qalm-inference and tests depend on it, never the app (check-isolation.sh).
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b12939/llama-b12939-xcframework.zip",
            checksum: "1c4054d74c44ab9749efe86671a3b61c8cf15507ea21a3c57071fd97e8b106f5"),
        .target(name: "QalmInferenceProtocol"),
        .target(name: "QalmInferenceService", dependencies: ["QalmInferenceProtocol"]),
        .executableTarget(name: "qalm-inference", dependencies: ["llama", "QalmInferenceProtocol", "QalmInferenceService"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@loader_path/../Frameworks"])]),
    ]
    + v2Targets.map { .target(name: $0, dependencies: ["QalmCore"]) }
    + v2Targets.map { .testTarget(name: "\($0)Tests", dependencies: [.target(name: $0)]) },
    swiftLanguageModes: [.v6]
)
