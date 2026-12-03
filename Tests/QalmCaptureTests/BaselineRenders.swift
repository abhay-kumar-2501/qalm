import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmCapture

/// P0 baseline renders of today's Capture surfaces: the text-from-screen instruction capsule
/// (over a stand-in frozen frame) and the snippets library in Settings. The colour picker is the
/// system `NSColorSampler` loupe and has no qalm view to render. Runs only under
/// `scripts/render.sh --baseline`.
@MainActor @Suite(.enabled(if: Render.baselineEnabled), .serialized)
struct BaselineRenders {
    @Test func ocrHint() throws {
        // The capsule sits at the top of the frozen screen frame; the backdrop stands in for it.
        let view = VStack { OCRHint().padding(.top, 24); Spacer() }
        try Render.baseline(view, id: .capture, state: "ocr", size: CGSize(width: 420, height: 120), frame: .bare)
    }

    @Test func snippets() throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnippetStore(fileURL: dir.appendingPathComponent("snippets.json"))
        try store.save(Snippet(name: "Email sign-off", keyword: "sig", text: "Best wishes,\nSam"))
        try store.save(Snippet(name: "Office address", keyword: "addr", text: "221B Baker Street, London NW1 6XE"))
        try store.save(Snippet(name: "Meeting link", keyword: "meet", text: "https://meet.example.com/sam"))
        let view = CaptureSettingsView(store: store, settings: FakeSettings()).formStyle(.grouped)
        try Render.baseline(view, id: .capture, state: "snippets", size: CGSize(width: 560, height: 420),
                            frame: .window(cornerRadius: 10), maxBytes: 600_000)
    }
}
