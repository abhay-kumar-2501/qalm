import Foundation
import QalmRenderKit
import Testing

/// Second pass of scripts/render.sh (docs/UI-REDESIGN-PRD.md 10.2): the manifest check and the
/// contact sheet. Runs only when render.sh sets QALM_RENDER_FINISH=1, after every render suite has
/// finished in the first pass (suites run in parallel, so this cannot share their pass).
@Suite(.enabled(if: Render.isEnabled && ProcessInfo.processInfo.environment["QALM_RENDER_FINISH"] == "1"), .serialized)
struct RenderFinishTests {
    @Test func everyExpectedRenderExists() throws {
        let root = try #require(Render.outputRoot)
        let env = ProcessInfo.processInfo.environment
        let manifest = env["QALM_RENDER_MANIFEST"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let missing = RenderCompleteness.missing(root: root, manifest: manifest, baseline: Render.baselineEnabled,
                                                 since: RenderCompleteness.runStart)
        #expect(missing == [], "\(missing.count) renders missing:\n\(missing.joined(separator: "\n"))")
    }

    @Test func writesTheContactSheet() throws {
        let root = try #require(Render.outputRoot)
        let url = try ContactSheet.write(root: root)
        let html = try String(contentsOf: url, encoding: .utf8)
        #expect(html.contains("<h2>Before and after</h2>") && !html.contains("<script"))
    }
}
