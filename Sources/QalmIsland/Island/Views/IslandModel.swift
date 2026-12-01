import CoreGraphics
import Foundation
import Observation
import QalmCore

/// A pinned metric shown while nothing else is happening: its compact text and the state that colours it.
struct IslandMetricGlyph: Sendable, Equatable {
    var text: String
    var state: MetricState
}

/// An action in the expanded Island: one of the primary's actions or a registered verb.
struct IslandQuickAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let run: @MainActor () -> Void
}

/// The colour role of a symbol: white unless it carries a meaning macOS also gives it.
enum IslandTone: Sendable, Equatable {
    case plain, caution, warning, camera

    init(_ tint: HUDTint) {
        switch tint {
        case .caution: self = .caution
        case .warning: self = .warning
        default: self = .plain
        }
    }
}

/// How one activity reads on the Island: a symbol, a value, an optional level bar, and the
/// lines the expanded Island adds. Derived from the activity alone (pure).
struct IslandFace: Sendable, Equatable {
    enum Value: Sendable, Equatable {
        case none
        case text(String)
        case countdown(until: Date)
        case stopwatch(since: Date)
    }

    var symbol: String
    var tone: IslandTone
    var value: Value
    /// 0...1: a level bar (volume, brightness).
    var level: Double?
    /// 0...1: a ring round the symbol (charging, a running timer).
    var progress: Double?
    var title: String
    /// The one line under the title when expanded.
    var subtitle: String?

    init(symbol: String, tone: IslandTone, value: Value, level: Double? = nil, progress: Double? = nil,
         title: String, subtitle: String? = nil) {
        self.symbol = symbol
        self.tone = tone
        self.value = value
        self.level = level
        self.progress = progress
        self.title = title
        self.subtitle = subtitle
    }

    init(_ activity: Activity) {
        symbol = activity.glyph.symbol.isEmpty ? "circle.fill" : activity.glyph.symbol
        tone = activity.kind == .privacy && activity.glyph.tint == .normal ? .camera : IslandTone(activity.glyph.tint)
        progress = activity.glyph.progress
        title = activity.title
        let subtitle = activity.subtitle.flatMap { $0.isEmpty ? nil : $0 }
        let firstRow = activity.rows.first.map { "\($0.label) \($0.value)" }
        switch activity.readout {
        case .level(let fraction):
            let level = min(max(fraction, 0), 1)
            self.level = level
            // The exact value travels in the subtitle ("62%", "412 nits", "Muted").
            value = .text(subtitle ?? Self.percent(level))
            self.subtitle = activity.rows.first?.value
        case .text(let text):
            level = nil
            value = .text(text)
            self.subtitle = subtitle ?? firstRow
        case .countdown(let until):
            level = nil
            value = .countdown(until: until)
            self.subtitle = subtitle ?? firstRow
        case .stopwatch(let since):
            level = nil
            value = .stopwatch(since: since)
            self.subtitle = subtitle ?? firstRow
        case .none:
            level = nil
            // A name (output device, Bluetooth device) reads as the value.
            value = subtitle.map { .text($0) } ?? .none
            self.subtitle = subtitle == nil ? firstRow : activity.rows.dropFirst().first.map { "\($0.label) \($0.value)" }
        }
    }

    /// "62%": no space, as macOS writes a level.
    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }
}

/// What every Island on every display shows. Views observe it; the controller writes it.
@MainActor @Observable final class IslandContentModel {
    var presentation: IslandPresentation = .idle
    /// A metric pinned to the Island from Telemetry (`island.rightGlyph = .metric`), shown while idle.
    var pinnedMetric: IslandMetricGlyph?
    /// The menu bar readout's full text while it has moved to the Island (8.2 step 4).
    var fallbackText: String?
    /// For the expanded Island while nothing else is happening.
    var batteryPercent: Double?
    var isCharging = false
    var quickActions: [IslandQuickAction] = []
    var rendering: HUDRendering = .standard

    /// The face of the primary, or of the idle readout (fallback text, pinned metric); nil while
    /// nothing is happening.
    var collapsedFace: IslandFace? {
        if let primary = presentation.primary { return IslandFace(primary.activity) }
        if let text = fallbackText {
            return IslandFace(symbol: "gauge.with.dots.needle.50percent", tone: .plain, value: .text(text), title: text)
        }
        if let metric = pinnedMetric {
            return IslandFace(symbol: "pin.fill", tone: metric.state == .normal ? .plain : .caution,
                              value: .text(metric.text), title: metric.text)
        }
        return nil
    }

    /// The face of the expanded Island: the primary, or the battery while idle.
    var expandedFace: IslandFace? {
        if let primary = presentation.primary { return IslandFace(primary.activity) }
        guard let percent = batteryPercent else { return nil }
        let symbol = isCharging ? "battery.100percent.bolt"
            : percent > 87 ? "battery.100percent" : percent > 62 ? "battery.75percent"
            : percent > 37 ? "battery.50percent" : percent > 12 ? "battery.25percent" : "battery.0percent"
        return IslandFace(symbol: symbol, tone: percent <= 10 && !isCharging ? .warning : .plain,
                          value: .text("\(Int(percent.rounded()))%"), title: "Battery",
                          subtitle: isCharging ? "Charging" : "On battery")
    }

    /// Privacy badges (6.4 rule 4): the mic or camera while in use and not the primary.
    var privacyBadges: [IslandEntry] {
        Array(presentation.badges.filter(\.rank.isPrivacy).prefix(IslandConstants.maxBadges))
    }

    /// The expanded actions: the primary's own, else the quick actions; three at most.
    var actions: [IslandQuickAction] {
        let own = (presentation.primary?.activity.actions ?? []).map { action in
            IslandQuickAction(id: action.id, title: action.title, symbol: action.symbol.isEmpty ? "circle" : action.symbol,
                              run: action.run)
        }
        return Array((own.isEmpty ? quickActions : own).prefix(IslandConstants.maxActions))
    }
}

/// One display's Island: its geometry and the mode its shape is in.
@MainActor @Observable final class IslandDisplayModel {
    let content: IslandContentModel
    var screen: IslandScreen
    var geometry: IslandGeometry
    var mode: IslandMode = .closed

    init(content: IslandContentModel, screen: IslandScreen) {
        self.content = content
        self.screen = screen
        geometry = IslandGeometry(screen: screen)
    }

    var visualState: IslandVisualState { IslandVisualState(mode) }
}
