import AppKit
import QalmCore

/// What the command bar rows ask the feature to do. The feature checks Accessibility, beeps on a
/// refusal and posts the activity, exactly as for the hotkeys.
@MainActor protocol WindowCommandPerforming: AnyObject {
    /// Snaps or restores the focused window of the app with `targetPID` (nil: the frontmost app).
    func performWindowCommand(_ command: WindowCommand, targetPID: pid_t?)
    func applyLayout(named name: String)
    /// Records the windows on screen, asks for a name with a prompt, saves. The verb-less menu
    /// path only; the command bar names layouts in the bar.
    func saveLayoutInteractively() async
    /// "Save window layout…" from the bar: records the windows on screen now and holds the
    /// result until it is named. False (and a beep) when there is nothing to record.
    func captureLayoutForNaming() -> Bool
    /// The arrangement held for naming, if any.
    var pendingLayout: WindowLayout? { get }
    /// Saves the held arrangement (capturing now if none is held) under `name`.
    func savePendingLayout(named name: String) -> Bool
    /// "Arrange window": opens the snap picker on the target app's focused window.
    func openPicker(targetPID: pid_t?)
    /// Screens, windows and the target frame for row previews; nil when nothing is known.
    func previewSnapshot() -> WindowPreviewSnapshot?
    /// Mini screens of a layout, apps not running dimmed.
    func layoutPreview(_ layout: WindowLayout) -> [MiniScreenSpec]
}

extension WindowCommandPerforming {
    func captureLayoutForNaming() -> Bool { false }
    var pendingLayout: WindowLayout? { nil }
    func savePendingLayout(named name: String) -> Bool { false }
    func openPicker(targetPID: pid_t?) {}
    func previewSnapshot() -> WindowPreviewSnapshot? { nil }
    func layoutPreview(_ layout: WindowLayout) -> [MiniScreenSpec] { [] }
}

/// Everything a window command's preview is drawn from, read once per query.
struct WindowPreviewSnapshot: Sendable {
    var screens: [ScreenInfo]
    var details: [ScreenDetails]
    var windows: [CGWindowEntry]
    /// The target window's AX frame; nil without Accessibility (then screen chrome and ghost only).
    var target: CGRect?
    var bundlePaths: [pid_t: String]
}

/// Section 2.6 and 10.19: "Window: Top Left Quarter" and the other placements, Restore, "Arrange
/// window", "Save Window Layout…" and one "Layout: <name>" row per saved layout. The rows act on
/// `CommandContext.targetApp` (the command bar never activates qalm). Nothing for the empty query.
@MainActor final class WindowCommandsProvider: CommandProvider {
    let id = "windows.commands"
    let feature = FeatureID.windows

    static let restoreHotkeyID: HotkeyID = "windows.restore"
    static let pickerHotkeyID: HotkeyID = "windows.picker"
    static let noShortcut = "no shortcut"
    /// The query a "Save window layout…" row leaves in the field.
    static let savePrefix = "save layout "

    private let hotkeys: any HotkeyRegistering
    private let store: WindowLayoutStore
    private weak var performer: (any WindowCommandPerforming)?

    init(hotkeys: any HotkeyRegistering, store: WindowLayoutStore, performer: any WindowCommandPerforming) {
        self.hotkeys = hotkeys
        self.store = store
        self.performer = performer
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let items: [CommandItem]
        if let name = Self.layoutName(fromQuery: query.text) {
            items = [saveAsItem(name: name)]
        } else {
            items = text.isEmpty ? [] : self.items(matching: text)
        }
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }

    /// The name typed after "save layout " (possibly empty), or nil when the query is not a save.
    static func layoutName(fromQuery query: String) -> String? {
        let trimmedLeading = String(query.drop { $0 == " " })
        guard trimmedLeading.lowercased().hasPrefix(savePrefix) else { return nil }
        return String(trimmedLeading.dropFirst(savePrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The rows whose title fuzzy-matches `text`, in declaration order.
    func items(matching text: String) -> [CommandItem] {
        var items: [CommandItem] = []
        var snapshot: WindowPreviewSnapshot??     // read at most once, only if a window row matches
        func preview() -> WindowPreviewSnapshot? {
            if let snapshot { return snapshot }
            let taken = performer?.previewSnapshot()
            snapshot = .some(taken)
            return taken
        }
        func fuzzy(_ title: String, _ alternates: [String]) -> Double? {
            ([title] + alternates).compactMap { FuzzyMatcher.score(query: text, candidate: $0)?.score }.max()
        }

        for action in SnapAction.allCases {
            guard let score = fuzzy("Window: \(action.title)", [action.title]) else { continue }
            let spec = preview().flatMap { Self.previewSpec(for: .snap(action), snapshot: $0) }
            items.append(CommandItem(
                id: "\(id):\(action.rawValue)", title: "Window: \(action.title)", icon: .symbol(action.symbol),
                score: Self.score(fuzzy: score),
                action: { [weak self] context in
                    self?.performer?.performWindowCommand(.snap(action), targetPID: context.targetApp?.processIdentifier)
                    return .dismiss
                },
                accessory: shortcutAccessory(for: action.hotkeyID),
                preview: spec.map { .miniScreen($0.spec) }, status: spec?.status))
        }
        if let score = fuzzy("Window: Restore", ["Restore"]) {
            let spec = preview().flatMap { Self.previewSpec(for: .restore, snapshot: $0) }
            items.append(CommandItem(
                id: "\(id):restore", title: "Window: Restore", icon: .symbol("arrow.uturn.backward.square"),
                score: Self.score(fuzzy: score),
                action: { [weak self] context in
                    self?.performer?.performWindowCommand(.restore, targetPID: context.targetApp?.processIdentifier)
                    return .dismiss
                },
                accessory: shortcutAccessory(for: Self.restoreHotkeyID),
                preview: spec.map { .miniScreen($0.spec) }))
        }
        if let score = fuzzy("Arrange window", ["Window: Arrange", "Snap picker", "Arrange"]) {
            let spec = preview().flatMap { Self.previewSpec(for: nil, snapshot: $0) }
            items.append(CommandItem(
                id: "\(id):picker", title: "Arrange window", subtitle: "Place the window with the keys",
                icon: .symbol("rectangle.3.group"), score: Self.score(fuzzy: score),
                action: { [weak self] context in
                    self?.performer?.openPicker(targetPID: context.targetApp?.processIdentifier)
                    return .dismiss
                },
                accessory: shortcutAccessory(for: Self.pickerHotkeyID),
                preview: spec.map { .miniScreen($0.spec) }))
        }
        if let score = fuzzy("Save Window Layout…", ["Window: Save Layout", "Save layout"]) {
            items.append(CommandItem(
                id: "\(id):saveLayout", title: "Save Window Layout…", subtitle: "Record where every open window is",
                icon: .symbol("square.and.arrow.down"), score: Self.score(fuzzy: score),
                action: { [weak self] _ in
                    // Capture first: that is the arrangement the user means. Then name it in the bar.
                    guard self?.performer?.captureLayoutForNaming() == true else { return .keepOpen }
                    return .replaceQuery(Self.savePrefix)
                }))
        }
        for layout in store.layouts {
            let name = layout.name
            guard let score = fuzzy("Layout: \(name)", []) else { continue }
            let count = layout.windows.count
            let specs = performer?.layoutPreview(layout) ?? []
            items.append(CommandItem(
                id: "\(id):layout:\(name)", title: "Layout: \(name)",
                subtitle: "\(count) \(count == 1 ? "window" : "windows") in \(layout.appCount) "
                    + "\(layout.appCount == 1 ? "app" : "apps")",
                icon: .symbol("rectangle.3.group"), score: Self.score(fuzzy: score),
                action: { [weak self] _ in
                    self?.performer?.applyLayout(named: name)
                    return .dismiss
                },
                accessory: .text(Self.windowCount(count)),
                preview: specs.isEmpty ? nil : .screens(specs, caption: MiniScreenBuilder.layoutCaption(layout))))
        }
        return items
    }

    /// "Save layout as 'Desk'": Return saves the arrangement held since "Save window layout…".
    func saveAsItem(name: String) -> CommandItem {
        let pending = performer?.pendingLayout
        let shown = name.isEmpty ? store.suggestedName() : name
        let specs = pending.map { performer?.layoutPreview($0) ?? [] } ?? []
        let replaces = store.layout(named: shown) != nil
        return CommandItem(
            id: "\(id):saveAs", title: "Save layout as ‘\(shown)’",
            subtitle: replaces ? "Replaces the layout with this name" : (name.isEmpty ? "Type a name" : nil),
            icon: .symbol("square.and.arrow.down"), score: 0.95,
            action: { [weak self] _ in
                guard let self, let performer = self.performer else { return .dismiss }
                return performer.savePendingLayout(named: shown) ? .dismiss : .keepOpen
            },
            accessory: pending.map { .text(Self.windowCount($0.windows.count)) },
            preview: specs.isEmpty ? nil : .screens(specs, caption: pending.map { MiniScreenBuilder.layoutCaption($0) } ?? []),
            status: "Save ↩")
    }

    /// `0.5 + 0.4 x fuzzy` (spec 2.6).
    static func score(fuzzy: Double) -> Double { 0.5 + 0.4 * fuzzy }

    static func windowCount(_ count: Int) -> String { "\(count) \(count == 1 ? "window" : "windows")" }

    /// The key bound to `id` now, or "no shortcut". A conflicted or disabled binding does not fire,
    /// so it is not shown as a way to run the command.
    func shortcut(for id: HotkeyID) -> String {
        switch hotkeys.state(of: id) {
        case .active(let combo), .suspended(let combo): return combo.displayString
        case .unbound, .featureDisabled, .conflict: return Self.noShortcut
        }
    }

    /// The bound key as glyphs (`["⌃", "⌥", "←"]`), nil when nothing that fires is bound.
    func shortcutAccessory(for id: HotkeyID) -> CommandAccessory? {
        switch hotkeys.state(of: id) {
        case .active(let combo), .suspended(let combo): return .shortcut(Self.glyphs(combo))
        case .unbound, .featureDisabled, .conflict: return nil
        }
    }

    static func glyphs(_ combo: KeyCombo) -> [String] {
        combo.modifiers.displayString.map(String.init) + [KeyCode.name(for: combo.keyCode, command: combo.modifiers.contains(.command)) ?? "Key\(combo.keyCode)"]
    }

    /// The target window's display with the placement ghost, and the resulting size. `command`
    /// nil draws the target only (the picker row). Display moves draw the destination display.
    static func previewSpec(for command: WindowCommand?, snapshot: WindowPreviewSnapshot)
        -> (spec: MiniScreenSpec, status: String?)? {
        let screens = snapshot.screens
        let axScreens = ScreenGeometry.axScreens(screens)
        guard !axScreens.isEmpty else { return nil }
        let index = snapshot.target.flatMap { ScreenGeometry.screenIndex(for: $0, in: axScreens) } ?? 0
        let visible = axScreens[index].visibleFrame
        let window = snapshot.target ?? SnapGeometry.centered(PlacementTiles.defaultWindow.size, in: visible)
        var ghost: CGRect?
        var shownIndex = index
        if case .snap(let action) = command {
            if let offset = action.displayOffset {
                if let destination = ScreenGeometry.neighbour(of: index, offset: offset, in: axScreens) {
                    shownIndex = destination
                    ghost = SnapGeometry.moved(window, from: visible, to: axScreens[destination].visibleFrame)
                }
            } else {
                ghost = SnapGeometry.frame(for: action, step: 0, window: window, visible: visible)
            }
        }
        let details = snapshot.details.indices.contains(shownIndex) ? snapshot.details[shownIndex] : nil
        guard let spec = MiniScreenBuilder.spec(screenAt: shownIndex, screens: screens, details: details,
                                                windows: snapshot.windows,
                                                bundlePath: { snapshot.bundlePaths[$0] },
                                                target: shownIndex == index ? snapshot.target : nil,
                                                ghost: ghost) else { return nil }
        return (spec, ghost.map { "\(GhostGeometry.sizeText($0)) pt" })
    }
}

extension SnapAction {
    /// SF Symbol for the command bar row.
    var symbol: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeft: return "rectangle.inset.topleading.filled"
        case .topRight: return "rectangle.inset.toptrailing.filled"
        case .bottomLeft: return "rectangle.inset.bottomleading.filled"
        case .bottomRight: return "rectangle.inset.bottomtrailing.filled"
        case .firstThird, .centerThird, .lastThird: return "rectangle.split.3x1"
        case .maximize: return "arrow.up.left.and.arrow.down.right"
        case .center: return "rectangle.center.inset.filled"
        case .nextDisplay, .previousDisplay: return "display"
        }
    }
}
