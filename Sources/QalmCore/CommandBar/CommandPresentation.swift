import Foundation
import SwiftUI

// Presentation additions to the command bar contract (design spec 3.13). Every type here is
// optional on `CommandItem` and defaults to nil or empty, so providers written before these
// existed compile and behave unchanged.

/// The section a row is listed under. Nil on an item means "from the provider ID table"
/// (`CommandGroup.default(forItemID:)`).
public enum CommandGroup: String, Sendable, CaseIterable, Codable {
    case answers, apps, commands, links, files, emoji, snippets

    /// Section header text, sentence case.
    public var title: String {
        switch self {
        case .answers: "Answers"
        case .apps: "Apps"
        case .commands: "Commands"
        case .links: "Quicklinks and scripts"
        case .files: "Files"
        case .emoji: "Emoji and symbols"
        case .snippets: "Snippets"
        }
    }

    /// The most rows a section shows (spec 3.4).
    public var cap: Int {
        switch self {
        case .answers: 3
        case .apps: 6
        case .commands: 8
        case .links: 6
        case .files: 8
        case .emoji: 32
        case .snippets: 8
        }
    }

    /// Kind label drawn at the trailing edge of a row ("Application", "Command", …).
    public var kindLabel: String {
        switch self {
        case .answers: "Answer"
        case .apps: "Application"
        case .commands: "Command"
        case .links: "Quicklink"
        case .files: "File"
        case .emoji: "Emoji"
        case .snippets: "Snippet"
        }
    }

    /// The provider ID table of spec 3.4. Anything not listed is a command.
    public static func `default`(forProviderID providerID: String) -> CommandGroup {
        switch providerID {
        case "launcher.calculator", "launcher.units", "launcher.timezones", "launcher.dates", "launcher.currency":
            .answers
        case "launcher.apps": .apps
        case "launcher.quicklinks", "launcher.scripts": .links
        case "launcher.files", "launcher.livequeries": .files
        case "launcher.emoji": .emoji
        default: .commands
        }
    }

    /// Group from an item ID (`"<providerID>:<key>"`). Capture rows whose ID starts
    /// `capture:snippet` are snippets; everything else goes through the provider table.
    public static func `default`(forItemID itemID: String) -> CommandGroup {
        if itemID.hasPrefix("capture:snippet") { return .snippets }
        let provider = itemID.split(separator: ":", maxSplits: 1).first.map(String.init) ?? itemID
        return .default(forProviderID: provider)
    }
}

/// The trailing accessory of a row (spec 3.5).
public enum CommandAccessory: Sendable, Equatable {
    /// Shortcut glyphs drawn as `ShortcutText`, e.g. `["⌃", "⌥", "←"]`.
    case shortcut([String])
    /// Caption text in tertiary, monospaced digits: a date, "Running", "5 windows".
    case text(String)
    /// A `TagLabel`.
    case tag(String, HUDTint)
    /// A non-interactive switch glyph showing the state.
    case toggle(Bool)
    /// A 64 × 4 capsule filled to `value` (0…1) with its percent text.
    case level(Double)
    /// A 16 × 16 colour swatch and its hex (`"#559286"`).
    case swatch(String)
    /// A live countdown to the date (`Text(timerInterval:)`).
    case countdown(Date)
    /// A checkmark: the current choice among siblings (audio devices).
    case checkmark
}

/// One label–value line in an answer card's alternates or a facts preview.
public struct CommandFact: Sendable, Equatable, Hashable {
    public var label: String
    public var value: String
    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

/// The hero answer card (spec 3.6): `leftValue` → `rightValue`, captions under each.
public struct AnswerCard: Sendable, Equatable {
    public var leftValue: String
    public var leftCaption: String
    public var rightValue: String
    public var rightCaption: String
    /// Up to three, drawn joined by " · ".
    public var footnotes: [String]
    /// "Copy as …" entries in the action panel.
    public var alternates: [CommandFact]

    public init(leftValue: String, leftCaption: String, rightValue: String, rightCaption: String,
                footnotes: [String] = [], alternates: [CommandFact] = []) {
        self.leftValue = leftValue
        self.leftCaption = leftCaption
        self.rightValue = rightValue
        self.rightCaption = rightCaption
        self.footnotes = Array(footnotes.prefix(3))
        self.alternates = alternates
    }

    /// What VoiceOver reads for the card.
    public var spokenText: String {
        "\(leftValue), \(leftCaption), equals \(rightValue), \(rightCaption)"
    }
}

/// What the detail pane shows for the selected row (spec 3.8).
public enum CommandPreview: Sendable {
    /// Drawn as the hero card when the item is the top hit or in the Answers section.
    case answer(AnswerCard)
    /// Thumbnail and metadata of a file.
    case file(URL)
    /// Icon, version, running state of an application bundle.
    case app(URL)
    /// Text or code. `language` nil = guess; `""` = prose.
    case text(String, language: String?)
    /// A colour: swatch and its formats. `"#RRGGBB"` or `"#RRGGBBAA"`.
    case color(hex: String)
    /// An image file.
    case image(URL)
    /// A title with an optional symbol and label–value rows.
    case facts(title: String, symbol: String?, rows: [CommandFact])
    /// One display with windows and a placement ghost (spec 4.1).
    case miniScreen(MiniScreenSpec)
    /// Several displays (a saved layout) with caption lines under them.
    case screens([MiniScreenSpec], caption: [String])
    /// A feature's own view.
    case custom(@MainActor @Sendable () -> AnyView)

    /// The answer card, if this is one.
    public var answer: AnswerCard? {
        if case .answer(let card) = self { return card }
        return nil
    }
}

/// An inline control on a row (spec 3.9). Tab moves key focus to it.
public enum CommandInlineControl: Sendable {
    case slider(value: Double, range: ClosedRange<Double>, step: Double, detents: [Double],
                format: @Sendable (Double) -> String,
                set: @MainActor @Sendable (Double) -> Void)
    case choices(options: [String], selected: Int?, pick: @MainActor @Sendable (Int) -> Void)

    /// `value` moved by `steps` × step, clamped to the range. Pure; used by the bar and tests.
    public static func adjusted(_ value: Double, by steps: Double, step: Double, in range: ClosedRange<Double>) -> Double {
        let raw = value + steps * step
        let snapped = (raw / step).rounded() * step
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    /// True when moving from `old` to `new` crossed or landed on a detent (haptic tick).
    public static func crossesDetent(from old: Double, to new: Double, detents: [Double]) -> Bool {
        guard old != new else { return false }
        let lo = min(old, new), hi = max(old, new)
        return detents.contains { $0 == new || ($0 > lo && $0 < hi) }
    }
}

/// Symbol, shortcut and role of a secondary action, parallel to `CommandItem.secondary`.
public struct CommandActionInfo: Sendable, Equatable {
    public enum Role: Sendable, Equatable { case normal, destructive }
    public var symbol: String?
    public var shortcut: [String]?
    public var role: Role

    public init(symbol: String? = nil, shortcut: [String]? = nil, role: Role = .normal) {
        self.symbol = symbol
        self.shortcut = shortcut
        self.role = role
    }

    /// Host fallback symbols by action title (spec 3.10), then a generic arrow.
    public static func defaultSymbol(forTitle title: String) -> String {
        let lower = title.lowercased()
        if lower.hasPrefix("reveal") { return "folder" }
        if lower.hasPrefix("copy path") { return "doc.on.doc" }
        if lower.hasPrefix("copy") { return "doc.on.doc" }
        if lower.hasPrefix("edit") { return "pencil" }
        if lower.hasPrefix("save as live query") { return "plus.magnifyingglass" }
        if lower.hasPrefix("pick as") { return "eyedropper" }
        if lower.hasPrefix("paste") { return "doc.on.clipboard" }
        if lower.hasPrefix("open") { return "arrow.up.forward.app" }
        if lower.hasPrefix("delete") || lower.hasPrefix("remove") { return "trash" }
        return "arrow.turn.down.right"
    }
}
