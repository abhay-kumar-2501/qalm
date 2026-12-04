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
    /// Secondary text after the value ("1:20" to full).
    var detail: String?
    /// One more line when expanded (adapter, draw, cycles, health).
    var extraLine: String?
    /// Drawn as the custom battery instead of an SF Symbol.
    var battery: IslandBatteryState?
    /// The battery's bolt sparks once when this face appears (plug-in).
    var sparks = false
    /// Drawn as this app's icon instead of the SF Symbol (the app playing audio).
    var appBundleID: String?
    /// A notice: the title is the primary line and the subtitle a message that wraps (up to
    /// `IslandConstants.maxMessageLines` lines) instead of a value.
    var isNotice = false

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

    /// The battery face: custom glyph, exact percentage, time to full or remaining, state.
    /// `compact` (the default: the closed Island beside the notch) is one short value, "96%",
    /// with no second line, so the charging peek stays as compact as a volume readout; the
    /// expanded Island asks for the full face (`compact: false`).
    static func battery(_ state: IslandBatteryState, title: String, sparks: Bool = false,
                        compact: Bool = true) -> IslandFace {
        var face = IslandFace(symbol: "battery.100percent", tone: .plain, value: .text(state.percentText ?? "--"),
                              title: title, subtitle: state.stateText)
        face.detail = compact ? nil : state.timeText
        face.extraLine = state.detailLine
        face.battery = state
        face.sparks = sparks
        return face
    }

    init(_ activity: Activity) {
        symbol = activity.glyph.symbol.isEmpty ? "circle.fill" : activity.glyph.symbol
        tone = activity.kind == .privacy && activity.glyph.tint == .normal ? .camera : IslandTone(activity.glyph.tint)
        progress = activity.glyph.progress
        title = activity.title
        appBundleID = IslandMediaSource.bundleID(fromActivityID: activity.id)
        if activity.readout == .none, activity.kind == .notice || IslandRanking.isNoticeID(activity.id) {
            // A notice with a message and no value (NoticeCenter's form): never in the value slot
            // (that holds short values such as "96%"); the title, then the message wrapped.
            // Notice-kind activities with a value ("Copied", script Done) keep the usual layout.
            isNotice = true
            level = nil
            value = .none
            let message = activity.subtitle.flatMap { $0.isEmpty ? nil : $0 }
            subtitle = message ?? activity.rows.first.map { "\($0.label) \($0.value)" }
            return
        }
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
    /// The battery, kept live from read-only metrics and the system's power state.
    var battery = IslandBatteryState()
    var quickActions: [IslandQuickAction] = []
    var rendering: HUDRendering = .standard

    /// The face of the primary, or of the idle readout (fallback text, pinned metric); nil while
    /// nothing is happening.
    var collapsedFace: IslandFace? {
        // A notice that is only a badge (after its peek) never hides the readout that moved to the
        // Island: the readout reads in the wings like any ongoing item. Keep awake still shows.
        if let primary = presentation.primary, !(primary.rank.isNotice && primary.rank.badgeOnly && fallbackText != nil) {
            if Self.isBatteryActivity(primary.id), battery.percent != nil {
                return .battery(battery, title: primary.activity.title, sparks: primary.id == "power.plug" && battery.onAC)
            }
            return IslandFace(primary.activity)
        }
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
        if let primary = presentation.primary {
            if Self.isBatteryActivity(primary.id), battery.percent != nil {
                return .battery(battery, title: "Battery", compact: false)
            }
            return IslandFace(primary.activity)
        }
        return battery.percent == nil ? nil : .battery(battery, title: "Battery", compact: false)
    }

    /// Power activities draw the battery: plug and unplug, charging, Low Power Mode, critical.
    static func isBatteryActivity(_ id: String) -> Bool {
        ["power.plug", "power.charging", "power.lowPower", "power.critical"].contains(id)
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
