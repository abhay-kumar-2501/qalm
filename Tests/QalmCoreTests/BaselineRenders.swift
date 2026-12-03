import Foundation
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmCore

/// P0 baseline renders of today's QalmCore surfaces that have no older snapshot suite: notices.
/// (The command bar baseline comes from `CommandBarSnapshotRenders`.) Runs only under
/// `scripts/render.sh --baseline`.
@MainActor @Suite(.enabled(if: Render.baselineEnabled), .serialized)
struct BaselineRenders {
    static let copied = Notice(id: "paste", title: "Copied, not pasted",
                               message: "qalm could not paste into this app. Paste with Command-V.",
                               symbol: "doc.on.clipboard",
                               actions: [Notice.Action(id: "settings", title: "Paste settings"),
                                         Notice.Action(id: "ok", title: "OK", role: .primary)])
    static let input = Notice(id: "input", title: "Shortcut clash with input sources",
                              message: "Control-Space switches input sources, so qalm uses Control-Option-Space for the command bar.")

    @Test func notices() throws {
        let one = NoticeView(notice: Self.copied) {}
        try Render.baseline(one, id: .notices, state: "notice", size: Render.fittingSize(one))
        let stack = VStack(spacing: 8) {
            NoticeView(notice: Self.input) {}.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            NoticeView(notice: Self.copied) {}.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        try Render.baseline(stack, id: .notices, state: "stacked", size: Render.fittingSize(stack), frame: .bare)
    }
}
