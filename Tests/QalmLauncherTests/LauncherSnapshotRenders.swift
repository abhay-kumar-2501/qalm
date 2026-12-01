import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmLauncher

/// Renders the launcher's own detail-pane previews (script, quicklink) to PNG files for design
/// review: `QALM_COMMANDBAR_SNAPSHOTS=<dir> scripts/test.sh --filter LauncherSnapshotRenders`.
/// Off unless the variable is set; it asserts nothing about pixels.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil))
struct LauncherSnapshotRenders {
    let pane = CGSize(width: 440, height: 340)

    @Test func renderPreviews() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] ?? ".")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var metadata = ScriptMetadata()
        metadata.title = "Deploy site"
        metadata.mode = .output
        metadata.arguments = ["branch"]
        metadata.timeout = 120
        let head = """
        #!/bin/zsh
        # @qalm.title Deploy site
        # @qalm.argument1 branch
        # @qalm.mode output
        set -euo pipefail
        branch="${1:-main}"
        echo "Deploying $branch…"
        git -C ~/Sites/blog fetch origin "$branch"
        if [ -n "$(git status --porcelain)" ]; then
          echo "Working tree is dirty" >&2
          exit 1
        fi
        rsync -az --delete public/ deploy@example.test:/srv/www/  # 2 retries
        """
        let entry = ScriptEntry(url: URL(fileURLWithPath: NSHomeDirectory() + "/Scripts/deploy.sh"), metadata: metadata,
                                title: "Deploy site", refusal: nil, contentHash: "h", risks: [], head: head)
        let danger = ScriptDanger(confirmRequested: false, hashStatus: .changed, risks: [])
        let link = Quicklink(name: "Code search", keyword: "gh", urlTemplate: "https://github.com/search?type=code&q={query}")
        let cases: [(String, CommandPreview?)] = [
            ("launcher-script-preview", LauncherPreviews.script(entry, danger: danger)),
            ("launcher-quicklink-preview", LauncherPreviews.quicklink(link, arguments: "swift testing")),
        ]
        for (name, preview) in cases {
            guard case .custom(let make)? = preview else {
                Issue.record("no custom preview: \(name)")
                continue
            }
            let view = ZStack {
                // A flat backdrop keeps the PNG small; the material card stands in for glass.
                Color(red: 0.45, green: 0.52, blue: 0.66)
                make()
                    .padding(16)
                    .frame(width: pane.width - 24, height: pane.height - 24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .frame(width: pane.width, height: pane.height)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                Issue.record("render failed: \(name)")
                continue
            }
            try png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}
