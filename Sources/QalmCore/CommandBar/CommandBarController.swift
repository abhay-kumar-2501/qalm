import AppKit
import SwiftUI

/// Hosts the command bar: owns the panel, feeds every keystroke to all registered providers,
/// merges their snapshots (section 3.5 ranking) and runs the chosen action.
///
/// The bar never activates qalm, so `NSWorkspace.frontmostApplication` stays the user's app
/// (passed to actions as `CommandContext.targetApp`). An action that posts keystrokes or needs
/// the target app's window to be key must call `context.host.hide()` first.
@MainActor public final class CommandBarController: NSObject, CommandBarHosting, NSTextFieldDelegate {
    private var providers: [any CommandProvider] = []
    private var tasks: [String: Task<Void, Never>] = [:]
    private var snapshots: [String: [CommandItem]] = [:]
    private var sequence: UInt64 = 0
    private var currentQuery = CommandQuery(text: "", sequence: 0)
    private var targetApp: NSRunningApplication?
    private let model = CommandBarModel()
    private var panel: CommandBarPanel?
    private var field: NSTextField?
    private var topEdge: CGFloat?

    public override init() {
        super.init()
        model.onRun = { [weak self] row in self?.run(row: row, secondary: nil) }
    }

    // MARK: CommandBarHosting

    public func register(_ provider: any CommandProvider) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            tasks.removeValue(forKey: provider.id)?.cancel()
            snapshots.removeValue(forKey: provider.id)
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        if isVisible { start(provider, for: currentQuery) }
    }

    public func unregister(providerID: String) {
        tasks.removeValue(forKey: providerID)?.cancel()
        snapshots.removeValue(forKey: providerID)
        providers.removeAll { $0.id == providerID }
        rebuild()
    }

    public func show(prefill: String?) {
        let front = NSWorkspace.shared.frontmostApplication
        if !isVisible {
            targetApp = (front == NSRunningApplication.current) ? nil : front
        }
        let panel = makePanelIfNeeded()
        let text = prefill ?? (isVisible ? field?.stringValue ?? "" : "")
        field?.stringValue = text
        if !isVisible {
            positionOnMouseScreen(panel)
            panel.makeKeyAndOrderFront(nil)
        }
        panel.makeFirstResponder(field)
        field?.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        queryChanged(text)
    }

    public func hide() {
        panel?.close()   // FloatingPanel.close -> onClose -> didClose()
    }

    public var isVisible: Bool { panel?.isVisible ?? false }

    /// The keys after `⌃⌥ +` in the empty query's footer line (spec 2.7). Asked each time the
    /// query changes, so it follows rebinding; the shell sets it from the hotkey registry. The
    /// footer is hidden while it returns nothing.
    public var emptyQueryKeys: @MainActor () -> [String] = { [] }

    /// IDs of registered providers in registration order (Diagnostics, tests).
    public var providerIDs: [String] { providers.map(\.id) }

    // MARK: Query handling

    public func controlTextDidChange(_ obj: Notification) {
        queryChanged(field?.stringValue ?? "")
    }

    private func queryChanged(_ text: String) {
        sequence += 1
        currentQuery = CommandQuery(text: text, sequence: sequence)
        model.selection = 0
        model.queryIsEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        model.footerKeys = model.queryIsEmpty ? emptyQueryKeys() : []
        resizePanel()
        for provider in providers { start(provider, for: currentQuery) }
    }

    private func start(_ provider: any CommandProvider, for query: CommandQuery) {
        let id = provider.id
        tasks[id]?.cancel()
        let stream = provider.results(for: query)
        tasks[id] = Task { [weak self] in
            var yielded = false
            for await items in stream {
                guard let self, !Task.isCancelled, self.currentQuery.sequence == query.sequence else { break }
                yielded = true
                self.snapshots[id] = items
                self.rebuild()
            }
            // A provider that finished without yielding has nothing for this query.
            if !yielded, !Task.isCancelled, let self, self.currentQuery.sequence == query.sequence {
                self.snapshots[id] = []
                self.rebuild()
            }
        }
    }

    private func rebuild() {
        let ordered = providers.map { snapshots[$0.id] ?? [] }
        model.rows = CommandRanking.merge(ordered)
        if model.selection >= model.rows.count { model.selection = max(model.rows.count - 1, 0) }
        resizePanel()
    }

    private func didClose() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        snapshots.removeAll()
        model.rows = []
        model.selection = 0
        topEdge = nil
        sequence += 1
        currentQuery = CommandQuery(text: "", sequence: sequence)
    }

    // MARK: Running

    private func run(row: Int, secondary: Int?) {
        guard model.rows.indices.contains(row) else { return }
        let item = model.rows[row]
        let action: CommandAction
        if let secondary {
            guard item.secondary.indices.contains(secondary) else { NSSound.beep(); return }
            action = item.secondary[secondary].action
        } else {
            action = item.action
        }
        let context = CommandContext(query: currentQuery, host: self, targetApp: targetApp)
        Task { [weak self] in
            let outcome = await action(context)
            guard let self else { return }
            switch outcome {
            case .dismiss: self.hide()
            case .keepOpen: break
            case .replaceQuery(let text):
                if self.isVisible { self.show(prefill: text) }
            }
        }
    }

    private func showSecondaryMenu() {
        guard model.rows.indices.contains(model.selection), let panel, let content = panel.contentView else { return }
        let item = model.rows[model.selection]
        guard !item.secondary.isEmpty else { NSSound.beep(); return }
        let menu = NSMenu()
        let row = model.selection
        for (index, entry) in item.secondary.enumerated() {
            let menuItem = NSMenuItem(title: entry.title, action: #selector(secondaryMenuChosen(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.tag = row * 100 + index
            menu.addItem(menuItem)
        }
        let y = content.bounds.height - CommandBarLayout.fieldHeight - CommandBarLayout.listPadding
            - CGFloat(row + 1) * CommandBarLayout.rowHeight
        menu.popUp(positioning: nil, at: NSPoint(x: content.bounds.width - 220, y: y), in: content)
    }

    @objc private func secondaryMenuChosen(_ sender: NSMenuItem) {
        run(row: sender.tag / 100, secondary: sender.tag % 100)
    }

    // MARK: Keys

    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch UInt32(event.keyCode) {
        case KeyCode.escape:
            hide()
            return true
        case KeyCode.upArrow:
            moveSelection(-1)
            return true
        case KeyCode.downArrow:
            moveSelection(1)
            return true
        case KeyCode.returnKey, 76:   // Return, keypad Enter
            run(row: model.selection, secondary: mods.contains(.command) ? 0 : nil)
            return true
        default:
            break
        }
        if mods == [.command] {
            if event.keyCode == UInt16(KeyCode.k) {
                showSecondaryMenu()
                return true
            }
            let digits: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25]   // 1...9
            if let index = digits.firstIndex(of: UInt32(event.keyCode)) {
                run(row: index, secondary: nil)
                return true
            }
        }
        if mods == [.control] {
            if event.keyCode == UInt16(KeyCode.n) { moveSelection(1); return true }
            if event.keyCode == UInt16(KeyCode.p) { moveSelection(-1); return true }
        }
        return false
    }

    private func moveSelection(_ delta: Int) {
        guard !model.rows.isEmpty else { return }
        model.selection = (model.selection + delta + model.rows.count) % model.rows.count
    }

    // MARK: Panel

    private func makePanelIfNeeded() -> CommandBarPanel {
        if let panel { return panel }
        let panel = CommandBarPanel()
        panel.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        panel.closesOnEscape = true
        panel.onClose = { [weak self] in self?.didClose() }

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true

        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 22, weight: .regular)
        field.placeholderString = "Search apps, files and commands"
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false

        let host = NSHostingView(rootView: CommandBarResultsView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = []

        effect.addSubview(field)
        effect.addSubview(host)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 18),
            field.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -18),
            field.topAnchor.constraint(equalTo: effect.topAnchor, constant: 14),
            field.heightAnchor.constraint(equalToConstant: 28),
            host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            host.topAnchor.constraint(equalTo: effect.topAnchor, constant: CommandBarLayout.fieldHeight),
            host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
        self.panel = panel
        self.field = field
        return panel
    }

    private func panelHeight() -> CGFloat {
        let rows = CGFloat(model.rows.count)
        let list = rows == 0 ? 0 : rows * CommandBarLayout.rowHeight + 2 * CommandBarLayout.listPadding
        let footer = model.showsFooter ? CommandBarLayout.footerHeight : 0
        return CommandBarLayout.fieldHeight + list + footer
    }

    private func positionOnMouseScreen(_ panel: CommandBarPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let top = visible.minY + visible.height * 0.75
        topEdge = top
        let height = panelHeight()
        panel.setFrame(NSRect(x: visible.midX - CommandBarPanel.width / 2, y: top - height,
                              width: CommandBarPanel.width, height: height), display: true)
    }

    private func resizePanel() {
        guard let panel, isVisible else { return }
        let height = panelHeight()
        let top = topEdge ?? panel.frame.maxY
        guard abs(panel.frame.height - height) > 0.5 else { return }
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - height, width: CommandBarPanel.width, height: height),
                       display: true)
    }
}
