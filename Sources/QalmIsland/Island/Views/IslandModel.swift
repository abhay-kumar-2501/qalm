import CoreGraphics
import Foundation
import Observation
import QalmCore

/// One status tile of the expanded tray (PWR, SOC, CPU, NET).
struct IslandTile: Sendable, Equatable, Identifiable {
    var id: String { label }
    var label: String
    var value: String
    var state: MetricState?
}

/// A pinned metric as an idle glyph: its compact, padded text and the state that colours it.
struct IslandMetricGlyph: Sendable, Equatable {
    var text: String
    var state: MetricState
}

/// A quick action under the tray: one of the primary's actions or a registered verb.
struct IslandQuickAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let run: @MainActor () -> Void
}

/// What every Island on every display shows. Views observe it; the controller writes it.
@MainActor @Observable final class IslandContentModel {
    var presentation: IslandPresentation = .idle
    var leftGlyph: IslandIdleGlyph = .battery
    var rightGlyph: IslandIdleGlyph = .coreBars
    /// 0...100, nil while unknown.
    var batteryPercent: Double?
    var isCharging = false
    /// Per-core load 0...100.
    var coreLoads: [Double] = []
    /// Idle glyphs that are metrics (`IslandIdleGlyph.metric`), by metric; absent while the hub
    /// does not have the metric.
    var metricGlyphs: [MetricID: IslandMetricGlyph] = [:]
    /// The menu bar readout's full text while it has moved to the Island (8.2 step 4).
    var fallbackText: String?
    var tiles: [IslandTile] = []
    var quickActions: [IslandQuickAction] = []
    var rendering: HUDRendering = .standard

    /// The actions row: the primary's own actions, then the quick actions, five at most.
    var actions: [IslandQuickAction] {
        let own = (presentation.primary?.activity.actions ?? []).map { action in
            IslandQuickAction(id: action.id, title: action.title, symbol: action.symbol.isEmpty ? "circle" : action.symbol,
                              run: action.run)
        }
        return Array((own + quickActions).prefix(5))
    }
}

/// One display's Island: geometry, wings and tray state.
@MainActor @Observable final class IslandDisplayModel {
    let content: IslandContentModel
    var screen: IslandScreen
    var geometry: IslandGeometry
    var plan: WingPlan = .none
    var expanded = false
    var trayLayout = IslandTrayLayout.make(detailLines: 0, hasOthers: false, hasActions: true)
    /// The no-notch pill is on screen.
    var pillShown = false

    init(content: IslandContentModel, screen: IslandScreen) {
        self.content = content
        self.screen = screen
        geometry = IslandGeometry(screen: screen)
    }

    var visualState: IslandVisualState {
        if expanded { return .expanded }
        if plan.peek { return .peek }
        return content.presentation.isIdle ? .idle : .live
    }
}
