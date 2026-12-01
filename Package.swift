// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "MACE",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "MACECore"),
        .target(name: "MACELauncher",  dependencies: ["MACECore"]),
        .target(name: "MACEClaude",    dependencies: ["MACECore"]),
        .target(name: "MACEWindows",   dependencies: ["MACECore"]),
        .target(name: "MACEClipboard", dependencies: ["MACECore"]),
        .executableTarget(name: "MACE", dependencies:
            ["MACECore", "MACELauncher", "MACEClaude", "MACEWindows", "MACEClipboard"]),
        .testTarget(name: "MACECoreTests",      dependencies: ["MACECore"]),
        .testTarget(name: "MACELauncherTests",  dependencies: ["MACELauncher"]),
        .testTarget(name: "MACEClaudeTests",    dependencies: ["MACEClaude"]),
        .testTarget(name: "MACEWindowsTests",   dependencies: ["MACEWindows"]),
        .testTarget(name: "MACEClipboardTests", dependencies: ["MACEClipboard"]),
    ],
    swiftLanguageModes: [.v6]
)
