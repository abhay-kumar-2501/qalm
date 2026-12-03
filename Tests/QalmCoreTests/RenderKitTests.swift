import AppKit
import Foundation
import QalmRenderKit
import SwiftUI
import Testing

/// The render kit's own contract (docs/UI-REDESIGN-PRD.md 10). Always on, no PNG written.
@MainActor @Suite struct RenderKitTests {
    static let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    @Test func everySurfaceHasAnOwnerTargetAndAMainState() {
        let fm = FileManager.default
        for id in SurfaceID.allCases {
            #expect(!id.requiredStates.isEmpty, "\(id.rawValue) has no states")
            #expect(Set(id.requiredStates).count == id.requiredStates.count, "\(id.rawValue) repeats a state")
            #expect(id.reviewStates.isSubset(of: Set(id.requiredStates)), "\(id.rawValue) review state not required")
            #expect(fm.fileExists(atPath: Self.testsDir.appendingPathComponent(id.owner).path), "\(id.owner) missing")
        }
    }

    @Test func autopilotSurfacesAreFollowUpWithNoBaseline() {
        for id in [SurfaceID.autopilot, .autopilotQuiet] {
            #expect(id.tag == .followUp && id.baseline != .expected && id.owner == "QalmAutopilotUITests")
        }
        #expect(SurfaceID.allCases.filter { $0.baseline == .expected }.allSatisfy { !$0.owner.hasPrefix("QalmAutopilot") })
    }

    @Test func matrixFollowsSection10_4() {
        #expect(RenderMatrix.path(theme: "ion", id: .commandbar, state: "suggestions", variant: .dark)
                == "ion/commandbar/commandbar-suggestions-dark.png")
        // Review-set states in all three themes; other states in the default theme only.
        #expect(RenderMatrix.themes(.commandbar, state: "suggestions") == RenderMatrix.builtInThemes)
        #expect(RenderMatrix.themes(.commandbar, state: "loading") == [RenderMatrix.defaultTheme])
        // Full surfaces: main state in all four variants, other states dark and light.
        #expect(RenderMatrix.variants(.commandbar, state: "suggestions") == Set(Variant.allCases))
        #expect(RenderMatrix.variants(.commandbar, state: "emoji") == [.dark, .light])
        #expect(RenderMatrix.variants(.time, state: "timers") == [.dark, .light])
        #expect(RenderMatrix.variants(.kit, state: "controls") == [.dark, .light, .increaseContrast])
    }

    @Test func completenessFlagsForeignSurfacesAndMissingStates() {
        #expect(RenderCompleteness.problems(target: "QalmCoreTests", registered: [:]) == [])
        let foreign = RenderCompleteness.problems(target: "QalmCoreTests", registered: [.island: ["volume-peek"]])
        #expect(foreign.count == 1 && foreign[0].contains("QalmIslandTests"))
        let partial = RenderCompleteness.problems(target: "QalmControlTests", registered: [.control: ["main"]],
                                                  enforced: [.control])
        #expect(partial == ["control: required state failure is not registered",
                            "control: required state single-display is not registered"])
        #expect(RenderCompleteness.problems(target: "QalmControlTests",
                                            registered: [.control: SurfaceID.control.requiredStates],
                                            enforced: [.control]) == [])
    }

    @Test func backdropsAreOpaqueAndDistinct() {
        let size = CGSize(width: 64, height: 48)
        var firstPixels: Set<String> = []
        for backdrop in Backdrop.allCases {
            let image = backdrop.image(pixels: size)
            #expect(image.width == 64 && image.height == 48)
            #expect(image.alphaInfo == .noneSkipLast)
            let rep = NSBitmapImageRep(cgImage: image)
            firstPixels.insert(rep.colorAt(x: 0, y: 0)?.description ?? "")
        }
        #expect(firstPixels.count == Backdrop.allCases.count)
    }

    @Test func contactSheetHasNoScriptsAndListsEveryPair() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-contact-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let html = try String(contentsOf: ContactSheet.write(root: dir), encoding: .utf8)
        #expect(!html.contains("<script"))
        for pair in ContactSheet.pairs { #expect(html.contains("<h3>\(pair.number). ")) }
        for id in SurfaceID.allCases { #expect(html.contains("<h3>\(id.rawValue) ")) }
    }

    /// Needs a window server; CI runners may not have one (PRD 10.6).
    nonisolated static var hasWindowServer: Bool { ProcessInfo.processInfo.environment["CI"] == nil }

    @Test(.enabled(if: RenderKitTests.hasWindowServer)) func anEmptyViewFailsTheBlankCheckOverAnyBackdrop() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-blank-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for frame in [RenderFrame.glass(cornerRadius: 16), .bare] {
            #expect(throws: RenderError.self) {
                try Render.write(EmptyView(), to: dir.appendingPathComponent("empty.png"), size: CGSize(width: 200, height: 120),
                                 variant: .dark, backdrop: .busy, frame: frame, settle: 0)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("empty.png").path))
        let text = Text("Hello, render kit").font(.largeTitle).padding()
        try Render.write(text, to: dir.appendingPathComponent("text.png"), size: CGSize(width: 320, height: 120),
                         variant: .dark, settle: 0)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("text.png").path))
    }

    @Test func filesFromAnEarlierRunDoNotSatisfyTheManifestCheck() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qalm-stale-\(UUID().uuidString)")
        let manifest = root.appendingPathComponent(".manifest")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: manifest, withIntermediateDirectories: true)
        let old = "ion/control/control-main-dark.png", new = "ion/control/control-main-light.png"
        for path in [old, new] {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }
        let start = Date()
        try fm.setAttributes([.modificationDate: start.addingTimeInterval(-3600)], ofItemAtPath: root.appendingPathComponent(old).path)
        try "\(old)\n\(new)\nion/control/control-failure-dark.png\n".write(to: manifest.appendingPathComponent("QalmControlTests.txt"),
                                                                         atomically: true, encoding: .utf8)
        let problems = RenderCompleteness.missing(root: root, manifest: manifest, baseline: false, since: start.addingTimeInterval(-1))
        #expect(problems == ["stale \(old) (registered in QalmControlTests)",
                             "missing ion/control/control-failure-dark.png (registered in QalmControlTests)"])
        // Without a start time only absence counts.
        #expect(RenderCompleteness.missing(root: root, manifest: manifest, baseline: false).count == 1)
    }
}
