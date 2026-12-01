import CoreGraphics

/// A window the switcher can bring forward.
@MainActor protocol SwitchableWindow: AnyObject {
    /// Un-minimize if needed, `AXRaise`, then activate the owning app.
    func focus()
}

@MainActor protocol WindowEnumerating: AnyObject {
    /// Rows in switcher order with the window each row acts on. Row IDs must be unique.
    func enumerate() -> [(row: SwitcherRow, window: any SwitchableWindow)]
}

/// Keys the switcher panel handles itself (they reach it only while it is key).
enum SwitcherKey: Equatable, Sendable {
    case up, down
    case tab(backward: Bool)
    case commit                 // Return or keypad Enter
    case cancel                 // Esc
    case deleteBackward
    case text(String)
}

/// Callbacks from the panel to the controller.
struct SwitcherCallbacks {
    /// Returns true if the key was handled (the event is then swallowed).
    var key: @MainActor (SwitcherKey) -> Bool
    /// A `flagsChanged` event arrived at the panel; `held` is whether ⌃ or ⌥ is still down.
    var modifiersChanged: @MainActor (_ held: Bool) -> Void
    var clicked: @MainActor (SwitcherRow.ID) -> Void
    /// The panel closed for a reason of its own (lost key status).
    var closed: @MainActor () -> Void
}

@MainActor protocol SwitcherPresenting: AnyObject {
    func show(_ model: SwitcherViewModel, callbacks: SwitcherCallbacks)
    func hide()
}

@MainActor protocol ModifierStateProviding: AnyObject {
    /// Whether ⌃ or ⌥ is physically held right now (`NSEvent.modifierFlags`, no event tap).
    var controlOrOptionHeld: Bool { get }
}

/// The per-window switcher on ⌃⌥Tab / ⌃⌥⇧Tab.
///
/// Each press arrives through the registered Carbon hotkeys. Release of the modifiers is seen
/// only by Avionics' own key panel, through a local `flagsChanged` monitor; there is no event tap
/// and no global monitor. If the modifiers are already up when the panel appears, it stays open
/// until Return, Esc or a click.
@MainActor final class WindowSwitcher {
    private let enumerator: any WindowEnumerating
    private let presenter: any SwitcherPresenting
    private let modifiers: any ModifierStateProviding
    let model = SwitcherViewModel()
    private var windows: [SwitcherRow.ID: any SwitchableWindow] = [:]
    /// True when the panel opened with the modifiers held: releasing them commits.
    private(set) var commitsOnRelease = false

    init(enumerator: any WindowEnumerating, presenter: any SwitcherPresenting,
         modifiers: any ModifierStateProviding) {
        self.enumerator = enumerator
        self.presenter = presenter
        self.modifiers = modifiers
    }

    var isOpen: Bool { model.session != nil }

    /// A switcher hotkey fired. Returns false when there is nothing to switch to.
    @discardableResult
    func hotkeyPressed(forward: Bool) -> Bool {
        if isOpen {
            model.session?.move(by: forward ? 1 : -1)
            return true
        }
        let entries = enumerator.enumerate()
        guard !entries.isEmpty else { return false }
        windows = Dictionary(entries.map { ($0.row.id, $0.window) }, uniquingKeysWith: { first, _ in first })
        model.session = SwitcherSession(rows: entries.map(\.row), forward: forward)
        presenter.show(model, callbacks: SwitcherCallbacks(
            key: { [weak self] in self?.handle($0) ?? false },
            modifiersChanged: { [weak self] held in self?.modifiersChanged(held: held) },
            clicked: { [weak self] id in self?.clicked(id) },
            closed: { [weak self] in self?.cancel() }))
        // Checked after the panel is key, so any later release reaches its flagsChanged monitor.
        commitsOnRelease = modifiers.controlOrOptionHeld
        return true
    }

    func modifiersChanged(held: Bool) {
        guard isOpen, commitsOnRelease, !held else { return }
        commit()
    }

    func handle(_ key: SwitcherKey) -> Bool {
        guard isOpen else { return false }
        switch key {
        case .up: model.session?.move(by: -1)
        case .down: model.session?.move(by: 1)
        case .tab(let backward): model.session?.move(by: backward ? -1 : 1)
        case .commit: commit()
        case .cancel: cancel()
        case .deleteBackward:
            guard let filter = model.session?.filter, !filter.isEmpty else { return true }
            let shorter = String(filter.dropLast())
            model.session?.setFilter(shorter)
        case .text(let text):
            let filter = (model.session?.filter ?? "") + text
            model.session?.setFilter(filter)
        }
        return true
    }

    func clicked(_ id: SwitcherRow.ID) {
        guard isOpen else { return }
        model.session?.select(id: id)
        commit()
    }

    /// Closes the panel and brings the selected window forward.
    func commit() {
        let target = model.session?.selected.flatMap { windows[$0.id] }
        close()
        target?.focus()
    }

    /// Closes the panel without changing focus.
    func cancel() {
        guard isOpen else { return }
        close()
    }

    private func close() {
        model.session = nil
        windows = [:]
        commitsOnRelease = false
        presenter.hide()
    }
}
