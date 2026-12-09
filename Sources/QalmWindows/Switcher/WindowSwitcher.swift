import CoreGraphics

/// A window the switcher can bring forward and act on.
@MainActor protocol SwitchableWindow: AnyObject {
    /// Un-minimize if needed, `AXRaise`, then activate the owning app.
    func focus()
    /// ⌘⌫: `AXPress` on the window's `AXCloseButton`. False when it has none or the press failed.
    func close() -> Bool
    /// ⌘M: minimise, or restore a minimised window. False when the app refused.
    func setMinimized(_ minimized: Bool) -> Bool
    /// ⌘H: hide the owning app.
    func hideApp() -> Bool
}

@MainActor protocol WindowEnumerating: AnyObject {
    /// Rows in switcher order with the window each row acts on. Row IDs must be unique.
    func enumerate() -> [(row: SwitcherRow, window: any SwitchableWindow)]
}

/// Keys the switcher panel handles itself (they reach it only while it is key).
enum SwitcherKey: Equatable, Sendable {
    case up, down
    /// Grid mode moves in two dimensions; the list ignores these.
    case left, right
    case tab(backward: Bool)
    case commit                 // Return or keypad Enter
    case cancel                 // Esc
    case deleteBackward
    case text(String)
    /// ⌘⌫: clear the filter when one is typed, else close the selected window. (⌘W closes the switcher, like Esc.)
    case closeWindow
    /// ⌘M: minimise or restore the selected window.
    case minimize
    /// ⌘H: hide the selected window's app.
    case hideApp
    /// ⌘↩: switch to the selected window and maximise it.
    case commitMaximize
    /// ⌘G: list ↔ grid, when grid is offered.
    case toggleStyle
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
/// only by qalm' own key panel, through a local `flagsChanged` monitor; there is no event tap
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

    /// Whether grid mode is offered now (Screen Recording and `windows.thumbnails`).
    var gridAvailable: @MainActor () -> Bool = { false }
    /// The remembered style (`windows.switcherStyle`) and where a ⌘G change is saved.
    var loadStyle: @MainActor () -> SwitcherStyle = { .list }
    var saveStyle: @MainActor (SwitcherStyle) -> Void = { _ in }
    /// ⌘↩: maximise the window of `pid` once it is focused.
    var maximize: @MainActor (pid_t) -> Void = { _ in }
    /// An extra key that could not act (no close button, the app refused).
    var refused: @MainActor () -> Void = {}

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
        model.gridAvailable = gridAvailable()
        model.style = model.gridAvailable ? loadStyle() : .list
        model.session = SwitcherSession(rows: SwitcherSections.displayOrder(entries.map(\.row)), forward: forward)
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
        let grid = model.style == .grid
        switch key {
        case .up:
            if grid { model.session?.moveInGrid(dx: 0, dy: -1) } else { model.session?.move(by: -1) }
        case .down:
            if grid { model.session?.moveInGrid(dx: 0, dy: 1) } else { model.session?.move(by: 1) }
        case .left:
            guard grid else { return false }
            model.session?.moveInGrid(dx: -1, dy: 0)
        case .right:
            guard grid else { return false }
            model.session?.moveInGrid(dx: 1, dy: 0)
        case .tab(let backward): model.session?.move(by: backward ? -1 : 1)
        case .commit: commit()
        case .commitMaximize: commit(maximizing: true)
        case .cancel: cancel()
        case .deleteBackward:
            guard let filter = model.session?.filter, !filter.isEmpty else { return true }
            let shorter = String(filter.dropLast())
            model.session?.setFilter(shorter)
        case .text(let text):
            let filter = (model.session?.filter ?? "") + text
            model.session?.setFilter(filter)
        case .closeWindow:
            // ⌘⌫ also clears typed text in most apps: with a filter typed, that is what it does.
            if let filter = model.session?.filter, !filter.isEmpty {
                model.session?.setFilter("")
            } else {
                closeSelected()
            }
        case .minimize: toggleMinimizedSelected()
        case .hideApp: hideSelectedApp()
        case .toggleStyle:
            guard model.gridAvailable else {
                refused()
                return true
            }
            model.style = model.style == .grid ? .list : .grid
            saveStyle(model.style)
        }
        return true
    }

    func clicked(_ id: SwitcherRow.ID) {
        guard isOpen else { return }
        model.session?.select(id: id)
        commit()
    }

    /// Closes the panel and brings the selected window forward.
    func commit(maximizing: Bool = false) {
        let row = model.session?.selected
        let target = row.flatMap { windows[$0.id] }
        close()
        target?.focus()
        if maximizing, target != nil, let pid = row?.pid { maximize(pid) }
    }

    /// Closes the panel without changing focus.
    func cancel() {
        guard isOpen else { return }
        close()
    }

    // MARK: - Extra keys (act on the selected row only, on the user's key press)

    private func closeSelected() {
        guard let row = model.session?.selected, let window = windows[row.id] else { return }
        guard window.close() else {
            refused()
            return
        }
        windows[row.id] = nil
        model.session?.remove { $0.id == row.id }
        if model.session?.rows.isEmpty == true { close() }
    }

    private func toggleMinimizedSelected() {
        guard let row = model.session?.selected, let window = windows[row.id] else { return }
        let minimize = !row.isMinimized
        guard window.setMinimized(minimize) else {
            refused()
            return
        }
        model.session?.update(id: row.id) { $0.isMinimized = minimize }
    }

    private func hideSelectedApp() {
        guard let row = model.session?.selected, let window = windows[row.id] else { return }
        guard window.hideApp() else {
            refused()
            return
        }
        let pid = row.pid
        model.session?.remove { $0.pid == pid }
        if model.session?.rows.isEmpty == true { close() }
    }

    private func close() {
        model.session = nil
        windows = [:]
        commitsOnRelease = false
        presenter.hide()
    }
}
