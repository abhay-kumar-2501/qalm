import AppKit
import QalmCore

/// Per-display software dimming (spec 10.11). Levels live only in memory: nothing is stored, and
/// the gamma table is restored on `dim off`, when the feature stops and on quit (the window
/// server also drops it if qalm dies, open point 19). Screen-parameter changes and wake reset
/// gamma, so the levels are reapplied then; those observers exist only while something is dimmed.
@MainActor final class DimmingController {
    enum Outcome: Equatable, Sendable {
        case done(String)
        case failed(String)
        var verbOutcome: VerbOutcome {
            switch self {
            case .done(let m): return .done(m)
            case .failed(let m): return .failed(m)
            }
        }
    }

    static let activityID = "control.dim"

    private let gamma: any GammaControlling
    private let activities: any ActivityPosting
    private let center: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    /// Dim percentage per display (1...100); absent means not dimmed.
    private(set) var levels: [UInt32: Int] = [:]
    /// The last non-zero level, for the hotkey toggle.
    private(set) var lastLevel = DimmingFeature.defaultLevel
    var onChange: (@MainActor () -> Void)?

    init(gamma: any GammaControlling, activities: any ActivityPosting,
         center: NotificationCenter = .default,
         workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.gamma = gamma
        self.activities = activities
        self.center = center
        self.workspaceCenter = workspaceCenter
    }

    var isDimmed: Bool { !levels.isEmpty }
    var observerCount: Int { tokens.count }

    // MARK: Displays

    func displays() -> [DimDisplay] { gamma.displays() }

    /// `nil`, `pointer`: the display under the pointer, else the main one. `main`: the main
    /// display. Anything else: a display whose name contains the text, or its numeric ID.
    func resolve(_ spec: String?) -> DimDisplay? {
        let all = gamma.displays()
        let main = all.first(where: \.isMain) ?? all.first
        let text = spec?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        switch text {
        case "", "pointer", "mouse", "current":
            if let id = gamma.displayUnderPointer(), let d = all.first(where: { $0.id == id }) { return d }
            return main
        case "main", "primary": return main
        case "all": return nil
        default:
            if let id = UInt32(text), let d = all.first(where: { $0.id == id }) { return d }
            let matches = all.filter { $0.name.lowercased().contains(text) }
            return matches.count == 1 ? matches[0] : nil
        }
    }

    func level(of display: UInt32) -> Int { levels[display] ?? 0 }

    // MARK: Actions

    func set(_ percent: Int, on display: DimDisplay) -> Outcome {
        let p = DimmingFeature.clamp(percent)
        if p == 0 { return off(display) }
        guard gamma.apply(factor: DimmingFeature.factor(percent: p), to: display.id) else {
            return .failed("Could not dim \(display.name)")
        }
        levels[display.id] = p
        lastLevel = p
        changed()
        return .done("\(display.name) dimmed \(p)%")
    }

    func step(darker: Bool, on display: DimDisplay) -> Outcome {
        set(DimmingFeature.stepped(level(of: display.id), darker: darker), on: display)
    }

    /// Undims one display (or every display with nil).
    @discardableResult func off(_ display: DimDisplay? = nil) -> Outcome {
        if let display {
            guard levels.removeValue(forKey: display.id) != nil else { return .done("\(display.name) is not dimmed") }
            // Only this display: the others keep their level and never flash.
            gamma.restore(display.id)
        } else {
            guard !levels.isEmpty else { return .done("Nothing is dimmed") }
            levels.removeAll()
            gamma.restoreAll()
        }
        changed()
        return .done(display.map { "\($0.name) undimmed" } ?? "Dimming off")
    }

    /// Puts every stored level back (screens changed, woke from sleep). Displays that are gone
    /// keep their level in case they return.
    func reapply() {
        guard isDimmed else { return }
        applyAll()
    }

    /// Feature switched off or quitting: restore gamma and drop every level and observer.
    func stop() {
        let wasDimmed = isDimmed
        levels.removeAll()
        removeObservers()
        if wasDimmed { gamma.restoreAll() }
        activities.end(id: Self.activityID)
        if wasDimmed { onChange?() }
    }

    // MARK: Private

    private func applyAll() {
        let present = Set(gamma.displays().map(\.id))
        for (id, p) in levels where present.contains(id) {
            _ = gamma.apply(factor: DimmingFeature.factor(percent: p), to: id)
        }
    }

    private func changed() {
        if isDimmed {
            installObservers()
            postActivity()
        } else {
            removeObservers()
            activities.end(id: Self.activityID)
        }
        onChange?()
    }

    private func installObservers() {
        guard tokens.isEmpty else { return }
        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.reapply() }
        }
        tokens.append((center, center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                  object: nil, queue: .main, using: handler)))
        tokens.append((workspaceCenter, workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                    object: nil, queue: .main, using: handler)))
        tokens.append((workspaceCenter, workspaceCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                                    object: nil, queue: .main, using: handler)))
    }

    private func removeObservers() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }

    private func postActivity() {
        let strongest = levels.values.max() ?? 0
        let names = gamma.displays().filter { levels[$0.id] != nil }.map { "\($0.name) \(levels[$0.id] ?? 0)%" }
        activities.post(Activity(
            id: Self.activityID, kind: .brightness, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "sun.min", tint: .caution),
            readout: .text("DIM \(strongest)%"),
            title: "Software dimming on",
            subtitle: names.isEmpty ? nil : names.joined(separator: ", "),
            actions: [ActivityAction(id: "control.dim.off", title: "Dim off", symbol: "sun.max") { [weak self] in
                self?.off()
            }]))
    }
}
