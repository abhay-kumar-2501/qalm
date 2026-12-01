// swift-tools-version: 6.2
import PackageDescription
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
            ["AvionicsCore", "AvionicsLauncher", "AvionicsClaude", "AvionicsWindows", "AvionicsClipboard"]),
        .testTarget(name: "AvionicsCoreTests",      dependencies: ["AvionicsCore"]),
        .testTarget(name: "AvionicsLauncherTests",  dependencies: ["AvionicsLauncher"]),
        .testTarget(name: "AvionicsClaudeTests",    dependencies: ["AvionicsClaude"]),
        .testTarget(name: "AvionicsWindowsTests",   dependencies: ["AvionicsWindows"]),
        .testTarget(name: "AvionicsClipboardTests", dependencies: ["AvionicsClipboard"]),
    ],
    swiftLanguageModes: [.v6]
)
