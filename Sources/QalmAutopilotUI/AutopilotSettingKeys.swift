import Foundation
import QalmCore

// The keys and value types the engine and the tools also read (budgets, prices, folders, app
// access, places, screenshots, the plan card, contacts, drafts, log retention) live in Core:
// `QalmCore/Autopilot/AutopilotSettings.swift`. Only the UI's own keys stay here.

public enum AutopilotSettingKeys {
    public static let firstRunAcknowledged = SettingKey<Bool>("autopilot.firstRunAcknowledged", default: false)
    public static let showDoneCard = SettingKey<Bool>("autopilot.island.showDoneCard", default: true)
}

/// What leaves the Mac, in plain words (10A.5), for the first-run screen and the settings pane.
public enum AutopilotDisclosure {
    public static let title = "What leaves your Mac"
    public static let paragraphs = [
        "While a task runs, qalm sends the Anthropic API your instruction, the plan, what each tool was asked to do and what it found (file names, text excerpts, window contents) and, for tasks that need to see a window, screenshots of that window.",
        "Nothing else leaves your Mac. Logs stay on your Mac for 30 days.",
        "A background task asks before anything it cannot undo, never sends email or messages (it prepares drafts), and never touches passwords, payments or System Settings.",
    ]
    public static var text: String { paragraphs.joined(separator: "\n\n") }
}
