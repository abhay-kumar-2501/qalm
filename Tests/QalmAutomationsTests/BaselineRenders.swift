import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmAutomations

/// P0 baseline renders of today's Settings > Automations pane: with rules from two templates,
/// and empty. Runs only under `scripts/render.sh --baseline`.
@MainActor @Suite(.enabled(if: Render.baselineEnabled), .serialized)
struct BaselineRenders {
    let size = CGSize(width: 620, height: 520)

    @Test func automationsPane() throws {
        let empty = Harness()
        let emptyHost = AutomationsHost()
        emptyHost.engine = empty.engine
        try Render.baseline(AutomationsPane(host: emptyHost), id: .automations, state: "empty", size: size,
                            frame: .window(cornerRadius: 10), maxBytes: 600_000)

        let h = Harness()
        for id in ["lowBattery", "deskMode"] {
            if let template = RuleTemplates.template(id) { _ = h.engine.add(template.makeRule()) }
        }
        let host = AutomationsHost()
        host.engine = h.engine
        try Render.baseline(AutomationsPane(host: host), id: .automations, state: "list", size: size,
                            frame: .window(cornerRadius: 10), maxBytes: 600_000)
    }
}
