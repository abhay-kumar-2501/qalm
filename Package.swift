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

/// UI redesign render kit (docs/UI-REDESIGN-PRD.md section 10): test support only. Every test
/// target outside Autopilot depends on it so render suites can be added without touching this
/// file again; the app never links it (scripts/check-isolation.sh).
let renderKit: Target.Dependency = .target(name: "QalmRenderKit")
let autopilotTestTargets: Set<String> = ["QalmAutopilot", "QalmAutopilotTools", "QalmAutopilotUI"]
// Split out (typed) so the manifest type-checks quickly.
let v2Libraries: [Target] = v2Targets.map { .target(name: $0, dependencies: ["QalmCore"]) }
let v2Tests: [Target] = v2Targets.map { name in
    let deps: [Target.Dependency] = autopilotTestTargets.contains(name) ? [.target(name: name)] : [.target(name: name), renderKit]
    return .testTarget(name: "\(name)Tests", dependencies: deps)
}

let package = Package(
    name: "qalm",
    platforms: [.macOS(.v26)],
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
        .testTarget(name: "QalmCoreTests",      dependencies: ["QalmCore", renderKit]),
        .testTarget(name: "QalmLauncherTests",  dependencies: ["QalmLauncher", renderKit]),
        .testTarget(name: "QalmClaudeTests",    dependencies: ["QalmClaude", renderKit]),
        .testTarget(name: "QalmWindowsTests",   dependencies: ["QalmWindows", renderKit]),
        .testTarget(name: "QalmClipboardTests", dependencies: ["QalmClipboard", renderKit]),
        // Autopilot eval (PRD 10.1): fakes, cassettes and the runner. Test and eval only: the
        // app target above never depends on it.
        .target(name: "QalmAutopilotTestKit", dependencies: ["QalmCore", "QalmAutopilot", "QalmAutopilotTools"]),
        .executableTarget(name: "qalm-eval", dependencies: ["QalmCore", "QalmAutopilot", "QalmAutopilotTestKit"]),
        .target(name: "QalmRenderKit", dependencies: ["QalmCore"]),
        // The shell's own views (menu, Settings, onboarding, cheat sheet, what's new), rendered
        // and tested through `@testable import qalm`.
        .testTarget(name: "QalmShellTests", dependencies: ["qalm", "QalmCore", renderKit]),
        .testTarget(name: "QalmAutopilotEvalTests", dependencies: ["QalmCore", "QalmAutopilotTestKit"],
                    exclude: ["Tasks", "Fixtures"]),
    ]
    + v2Libraries
    + v2Tests,
    swiftLanguageModes: [.v6]
)
