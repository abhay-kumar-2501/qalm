import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmLauncher

/// P0 baseline render of today's script output panel. (Live query windows use a private view and
/// a live Spotlight query, so they have no baseline; the launcher's detail-pane previews are part
/// of the command bar.) Runs only under `scripts/render.sh --baseline`.
@MainActor @Suite(.enabled(if: Render.baselineEnabled), .serialized)
struct BaselineRenders {
    @Test func scriptOutput() throws {
        var metadata = ScriptMetadata()
        metadata.title = "Deploy site"
        metadata.mode = .output
        let entry = ScriptEntry(url: URL(fileURLWithPath: NSHomeDirectory() + "/Scripts/deploy.sh"), metadata: metadata,
                                title: "Deploy site", refusal: nil, contentHash: "h", risks: [], head: "")
        let model = ScriptRunModel(entry: entry, arguments: ["main"])
        model.begin()
        model.finish(ScriptRunResult(output: """
            Deploying main…
            From github.com:sam/blog
             * branch            main       -> FETCH_HEAD
            sending incremental file list
            index.html
            posts/2026/12/redesign.html
            sent 48,211 bytes  received 1,204 bytes  32,943.33 bytes/sec
            Done in 1.2 s.
            """, truncated: false, exitCode: 0, signal: nil, duration: 1.24, timedOut: false, stopped: false,
            launchError: nil))
        try Render.baseline(ScriptOutputView(model: model, close: {}), id: .scripts, state: "output",
                            size: CGSize(width: 560, height: 380))
    }
}
