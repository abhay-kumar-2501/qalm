import AppKit
import SwiftUI

/// Hosts the command bar: owns the panel, feeds every keystroke to all registered providers,
/// merges their snapshots (frecency, then `CommandRanking.merge` with the sectioned limit, then
/// `CommandSectioning`) and runs the chosen action (design spec 3).
///
/// The bar never activates qalm, so `NSWorkspace.frontmostApplication` stays the user's app
/// (passed to actions as `CommandContext.targetApp`). An action that posts keystrokes or needs
/// the target app's window to be key must call `context.host.hide()` first.
///
/// Idle cost is zero: every task (providers, dwell, resize, toast) belongs to the visible panel
/// and is cancelled in `didClose`, and the thumbnail cache is emptied there.
@MainActor public final class CommandBarController: NSObject, CommandBarHosting, NSTextFieldDelegate {
    private var providers: [any CommandProvider] = []
    private var tasks: [String: Task<Void, Never>] = [:]
    private var snapshots: [String: [CommandItem]] = [:]
    /// Providers whose snapshot is from an earlier query (they have not answered this one yet).
    /// Their rows stay on screen briefly so the list does not flash, but Return and clicks never
    /// run them, and they are dropped after `staleGrace`.
    private var staleProviderIDs: Set<String> = []
    private var staleTask: Task<Void, Never>?
    /// Return (or a click) on a row from the previous query: run once fresh rows are in.
    private var queuedRun: (row: Int, secondary: Int?)?
    /// How long rows from the previous query may stay on screen (async providers: files).
    static let staleGrace: Duration = .milliseconds(150)
    /// `staleGrace`, adjustable by tests so they do not depend on timing.
    var staleGraceDuration: Duration = CommandBarController.staleGrace
    private var sequence: UInt64 = 0
    private var currentQuery = CommandQuery(text: "", sequence: 0)
    private var targetApp: NSRunningApplication?
    let model = CommandBarModel()
    private var panel: CommandBarPanel?
    private(set) var field: NSTextField?
    private var topEdge: CGFloat?
    private var suggestions: [CommandItem] = []
    /// The user moved the selection during this query: keep it on the same row as results stream in.
    private var selectionMoved = false
    /// A provider update asked for a rebuild that has not run yet (see `scheduleRebuild`).
    private var rebuildPending = false
    /// The running apps' bundle paths (tests replace it).
    var runningAppPaths: @MainActor () -> Set<String> = {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
    }
    /// Where launch and quit notifications come from (tests use their own).
    var workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    private(set) var runningAppsFresh = false
    private var workspaceObservers: [any NSObjectProtocol] = []
    /// Rebuilds run so far (tests assert that provider updates coalesce).
    private(set) var rebuildCount = 0
    private var dwellTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var storedDetailMode: CommandDetailPaneMode = .auto

    public override init() {
        super.init()
        model.onRun = { [weak self] row in self?.run(row: row, secondary: nil) }
        model.onSelect = { [weak self] row in self?.select(row) }
        model.onControlValue = { [weak self] value in self?.setControlValue(value) }
        model.onChoice = { [weak self] index in self?.pickChoice(index) }
    }

    // MARK: Shell configuration

    /// The keys after `⌃⌥ +` in the empty query's action bar (spec 2.7). Asked each time the
    /// query changes, so it follows rebinding; the shell sets it from the hotkey registry.
    public var emptyQueryKeys: @MainActor () -> [String] = { [] }

    /// Frecency and suggestions (spec 3.4); nil keeps no history.
    public var usage: (any CommandUsageStoring)?

    /// Where the preview-pane choice (`launcher.detailPane`) and `launcher.escClearsFirst` live.
    public var settings: (any SettingsStoring)? {
        didSet { if let settings { storedDetailMode = settings.get(.launcherDetailPane) } }
    }

    /// Pastes text into the target app (⇧↩ on an answer). The shell hides the bar, copies with
    /// the own-write mark, waits and posts ⌘V; without it the bar copies instead.
    public var pasteText: (@MainActor (String) async -> Void)?

    /// The app that was in front when the bar opened (nil when that was qalm itself).
    public var targetApplication: NSRunningApplication? { targetApp }

    /// Marks the bar's own pasteboard writes (⌘C, "Copy as …").
    public var pasteboardGuard: PasteboardGuard?

    /// Preview pane: automatic (after a 120 ms dwell), always, never. ⌘Y changes it; the
    /// choice is written to `settings`.
    public var detailPaneMode: CommandDetailPaneMode {
        get { storedDetailMode }
        set {
            storedDetailMode = newValue
            settings?.set(.launcherDetailPane, newValue)
            updateDetail()
        }
    }

    /// The clock for frecency (tests).
    var now: @MainActor () -> Date = { Date() }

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
        let opening = !isVisible
        if opening {
            let front = NSWorkspace.shared.frontmostApplication
            targetApp = (front == NSRunningApplication.current) ? nil : front
            model.targetAppName = targetApp?.localizedName
            model.targetAppIcon = targetApp?.icon
            if let settings { storedDetailMode = settings.get(.launcherDetailPane) }
        }
        let panel = makePanelIfNeeded()
        // Invoked again during the Esc fade: stay.
        panel.cancelDismiss()
        let text = prefill ?? (opening ? "" : field?.stringValue ?? "")
        field?.stringValue = text
        if opening {
            queryChanged(text)
            positionOnMouseScreen(panel)
            animateIn(panel)
        } else {
            queryChanged(text)
        }
        // SwiftUI places the hosted field on layout; make sure it is in the window first.
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.makeFirstResponder(field)
        field?.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    /// Closes at once (actions that hand focus back to the target app).
    public func hide() {
        panel?.alphaValue = 1
        panel?.close()   // FloatingPanel.close -> onClose -> didClose()
    }

    public var isVisible: Bool { panel?.isVisible ?? false }

    /// IDs of registered providers in registration order (Diagnostics, tests).
    public var providerIDs: [String] { providers.map(\.id) }

    // MARK: Query handling

    public func controlTextDidChange(_ obj: Notification) {
        queryChanged(field?.stringValue ?? "")
    }

    func queryChanged(_ text: String) {
        sequence += 1
        currentQuery = CommandQuery(text: text, sequence: sequence)
        model.query = text
        model.selection = 0
        selectionMoved = false
        model.controlFocused = false
        model.controlValue = nil
        model.choiceIndex = nil
        model.actionPanel.close()
        model.footerKeys = model.queryIsEmpty ? emptyQueryKeys() : []
        suggestions = model.queryIsEmpty ? makeSuggestions() : []
        queuedRun = nil
        markSnapshotsStale()
        rebuild()
        for provider in providers { start(provider, for: currentQuery) }
    }

    /// Most characters a matching provider sees. A pasted wall of text must not make the file,
    /// quicklink and live-query providers chew on it per keystroke. Every other provider (Ask
    /// Claude, scripts, automations) and every action gets the whole query.
    static let providerQueryLimit = 256
    static let cappedProviderIDs: Set<String> = ["launcher.files", "launcher.quicklinks", "launcher.livequeries"]

    static func query(_ query: CommandQuery, for providerID: String) -> CommandQuery {
        guard cappedProviderIDs.contains(providerID), query.text.count > providerQueryLimit else { return query }
        return CommandQuery(text: String(query.text.prefix(providerQueryLimit)), sequence: query.sequence, once: query.once)
    }

    private func markSnapshotsStale() {
        staleProviderIDs = Set(snapshots.compactMap { $0.value.isEmpty ? nil : $0.key })
        staleTask?.cancel()
        staleTask = nil
        guard !staleProviderIDs.isEmpty else { return }
        let grace = staleGraceDuration
        staleTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, !Task.isCancelled else { return }
            self.dropStaleSnapshots()
        }
    }

    /// Providers that still have not answered the current query lose their old rows.
    func dropStaleSnapshots() {
        staleTask?.cancel()
        staleTask = nil
        guard !staleProviderIDs.isEmpty else { return }
        for id in staleProviderIDs { snapshots[id] = [] }
        staleProviderIDs = []
        rebuild()
    }

    /// True when `item` is shown only because of an earlier query.
    func isStale(_ item: CommandItem) -> Bool {
        guard !staleProviderIDs.isEmpty else { return false }
        let inStale = staleProviderIDs.contains { snapshots[$0]?.contains { $0.id == item.id } ?? false }
        guard inStale else { return false }
        return !snapshots.contains { !staleProviderIDs.contains($0.key) && $0.value.contains { $0.id == item.id } }
    }

    private func start(_ provider: any CommandProvider, for query: CommandQuery) {
        let id = provider.id
        tasks[id]?.cancel()
        let stream = provider.results(for: Self.query(query, for: id))
        tasks[id] = Task { [weak self] in
            var yielded = false
            for await items in stream {
                guard let self, !Task.isCancelled, self.currentQuery.sequence == query.sequence else { break }
                yielded = true
                self.staleProviderIDs.remove(id)
                self.snapshots[id] = items
                self.scheduleRebuild()
            }
            // A provider that finished without yielding has nothing for this query.
            if !yielded, !Task.isCancelled, let self, self.currentQuery.sequence == query.sequence {
                self.staleProviderIDs.remove(id)
                self.snapshots[id] = []
                self.scheduleRebuild()
            }
        }
    }

    /// Frecency → merge (limit 48) → sections, with the suggestions on top of the empty query.
    /// In emoji mode (`:` queries) an emoji top hit stays in the grid as its first cell.
    static func sections(snapshots: [[CommandItem]], records: [CommandUsageRecord], suggestions: [CommandItem],
                         now: Date, emojiMode: Bool = false) -> [CommandSection] {
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let boosted = snapshots.map { Frecency.apply(to: $0, records: byID, now: now) }
        var seen = Set(suggestions.map(\.id))
        let merged = CommandRanking.merge(boosted, limit: CommandSectioning.mergeLimit).filter { seen.insert($0.id).inserted }
        var sections = CommandSectioning.sections(from: merged)
        if emojiMode, let top = sections.first, top.kind == .topHit, let item = top.items.first, item.resolvedGroup == .emoji {
            sections.removeFirst()
            if let index = sections.firstIndex(where: { $0.kind == .group(.emoji) }) {
                sections[index].items = Array(([item] + sections[index].items).prefix(CommandGroup.emoji.cap))
            } else {
                sections.insert(CommandSection(kind: .group(.emoji), items: [item]), at: 0)
            }
        }
        if !suggestions.isEmpty { sections.insert(CommandSection(kind: .suggestions, items: suggestions), at: 0) }
        return sections
    }

    /// Provider updates mark the results dirty and rebuild once per main-actor turn, however many
    /// providers yielded in that turn. A synchronous `rebuild()` in between satisfies the request.
    private func scheduleRebuild() {
        guard !rebuildPending else { return }
        rebuildPending = true
        Task { @MainActor [weak self] in
            guard let self, self.rebuildPending else { return }
            self.rebuild()
        }
    }

    private func rebuild() {
        rebuildPending = false
        rebuildCount += 1
        let keepID = selectionMoved ? model.selectedItem?.id : nil
        let previousID = model.selectedItem?.id
        model.sections = Self.sections(snapshots: providers.map { snapshots[$0.id] ?? [] },
                                       records: usage?.records ?? [], suggestions: suggestions, now: now(),
                                       emojiMode: CommandBarRules.modeChip(query: model.query) == "Emoji")
        if let keepID, let index = model.indexByID[keepID] {
            model.selection = index
        } else if !selectionMoved {
            model.selection = 0
        }
        if model.selection >= model.rows.count { model.selection = max(model.rows.count - 1, 0) }
        if model.rows.contains(where: { $0.resolvedGroup == .apps }) { refreshRunningApps() }
        if model.selectedItem?.id != previousID { selectionDidChange() } else { updateDetail() }
        resizePanel()
        // A Return pressed on a stale row runs now that every provider has answered (or the
        // grace period dropped the ones that did not).
        if let queued = queuedRun, staleProviderIDs.isEmpty {
            queuedRun = nil
            run(row: queued.row, secondary: queued.secondary)
        }
    }

    /// Running apps, read once per show and again only when an app launches or quits.
    private func refreshRunningApps() {
        guard !runningAppsFresh else { return }
        model.runningAppPaths = runningAppPaths()
        runningAppsFresh = true
        guard workspaceObservers.isEmpty else { return }
        let center = workspaceCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.runningAppsChanged() }
            })
        }
    }

    private func runningAppsChanged() {
        runningAppsFresh = false
        guard isVisible else { return }
        scheduleRebuild()
    }

    func stopWatchingRunningApps() {
        let center = workspaceCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        workspaceObservers = []
        runningAppsFresh = false
    }

    private func didClose() {
        stopWatchingRunningApps()
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        snapshots.removeAll()
        staleTask?.cancel()
        staleTask = nil
        staleProviderIDs = []
        queuedRun = nil
        [dwellTask, resizeTask, toastTask].forEach { $0?.cancel() }
        dwellTask = nil
        resizeTask = nil
        toastTask = nil
        suggestions = []
        model.sections = []
        model.selection = 0
        model.query = ""
        model.detailOpen = false
        model.controlFocused = false
        model.controlValue = nil
        model.choiceIndex = nil
        model.toast = nil
        model.commandHeld = false
        model.runningAppPaths = []
        model.actionPanel.close()
        model.targetAppIcon = nil
        topEdge = nil
        ThumbnailLoader.shared.removeAll()
        model.forgetPreviews()
        sequence += 1
        currentQuery = CommandQuery(text: "", sequence: sequence)
    }

    // MARK: Suggestions (empty query)

    private func makeSuggestions() -> [CommandItem] {
        guard let usage else { return [] }
        return Frecency.suggestions(from: usage.records, now: now(), limit: CommandBarLayout.suggestionLimit).map { record in
            CommandItem(id: record.id, title: record.title, subtitle: record.subtitle, icon: record.icon, score: 0,
                        action: { [weak self] _ in await self?.runSuggestion(record) ?? .keepOpen })
        }
    }

    @MainActor private final class TimeoutFlag {
        var fired = false
    }

    private enum SuggestionLookup: Sendable {
        case found(CommandItem)
        case gone
        case timedOut
    }

    /// Re-queries the suggestion's provider with its stored title and runs the row with the same
    /// id; drops the suggestion when the provider no longer offers it.
    private func runSuggestion(_ record: CommandUsageRecord) async -> CommandOutcome {
        let providerID = record.id.split(separator: ":", maxSplits: 1).first.map(String.init) ?? record.id
        guard let provider = providers.first(where: { $0.id == providerID }) else {
            dropSuggestion(record)
            return .keepOpen
        }
        let query = CommandQuery(text: record.title, sequence: sequence, once: true)
        let stream = provider.results(for: query)
        let id = record.id
        let flag = TimeoutFlag()
        let search = Task { @MainActor () -> CommandItem? in
            for await items in stream {
                if let match = items.first(where: { $0.id == id }) { return match }
            }
            return nil
        }
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            flag.fired = true
            search.cancel()
        }
        let found = await search.value
        timeout.cancel()
        let lookup: SuggestionLookup = found.map { .found($0) } ?? (flag.fired ? .timedOut : .gone)
        switch lookup {
        case .found(let item):
            usage?.recordRun(of: item, at: now())
            return await item.action(CommandContext(query: query, host: self, targetApp: targetApp))
        case .gone:
            dropSuggestion(record)
            return .keepOpen
        case .timedOut:
            NSSound.beep()
            return .keepOpen
        }
    }

    private func dropSuggestion(_ record: CommandUsageRecord) {
        usage?.remove(id: record.id)
        showToast(.failure("\(record.title) is no longer available"))
        if model.queryIsEmpty {
            suggestions = makeSuggestions()
            rebuild()
        }
    }

    // MARK: Selection and the detail pane

    private func select(_ row: Int) {
        guard model.rows.indices.contains(row) else { return }
        selectionMoved = true
        model.selection = row
        selectionDidChange()
    }

    private func moveSelection(_ delta: Int) {
        guard !model.rows.isEmpty else { return }
        select(CommandBarKeyMap.wrapped(model.selection, by: delta, count: model.rows.count))
    }

    private func selectionDidChange() {
        model.controlFocused = false
        model.controlValue = nil
        model.choiceIndex = nil
        updateDetail()
    }

    /// True when `item` has something for the pane (an answer draws the hero card instead).
    static func hasPanePreview(_ item: CommandItem?) -> Bool {
        guard let preview = item?.preview else { return false }
        return preview.answer == nil
    }

    /// Opens the pane after the dwell (or at once when the mode is `always`); once open it
    /// stays open while any row has a preview, and its content follows the selection.
    private func updateDetail() {
        dwellTask?.cancel()
        dwellTask = nil
        let anyPreview = model.rows.contains { Self.hasPanePreview($0) }
        guard detailPaneMode != .never, anyPreview else {
            setDetail(false)
            return
        }
        guard !model.detailOpen, Self.hasPanePreview(model.selectedItem) else { return }
        if detailPaneMode == .always {
            setDetail(true)
            return
        }
        let id = model.selectedItem?.id
        dwellTask = Task { [weak self] in
            try? await Task.sleep(for: NativeMotion.previewDwell)
            guard let self, !Task.isCancelled, self.model.selectedItem?.id == id else { return }
            self.setDetail(true)
        }
    }

    private func setDetail(_ open: Bool) {
        guard model.detailOpen != open else { return }
        model.detailOpen = open
        resizePanel()
    }

    private func toggleDetail() {
        if model.detailOpen {
            detailPaneMode = .never
        } else {
            storedDetailMode = detailPaneMode == .never ? .auto : .always
            settings?.set(.launcherDetailPane, storedDetailMode)
            if Self.hasPanePreview(model.selectedItem) { setDetail(true) } else { NSSound.beep() }
        }
    }

    // MARK: Running

    private func isSuggestion(_ item: CommandItem) -> Bool {
        model.showsSuggestions && model.sections[0].items.contains { $0.id == item.id }
    }

    func run(row: Int, secondary: Int?) {
        guard model.rows.indices.contains(row) else { NSSound.beep(); return }
        let item = model.rows[row]
        // A row left from the previous query is not what the user asked for: never run it.
        // The press is queued and runs on the fresh rows, within `staleGrace` at most.
        guard !isStale(item) else {
            queuedRun = (row, secondary)
            return
        }
        let action: CommandAction
        if let secondary {
            guard item.secondary.indices.contains(secondary) else { NSSound.beep(); return }
            action = item.secondary[secondary].action
        } else {
            action = item.action
        }
        if !isSuggestion(item) { usage?.recordRun(of: item, at: now()) }
        perform(action)
    }

    private func perform(_ action: @escaping CommandAction) {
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

    /// ⇧↩ (spec 3.6): an answer's right value goes into the target app; any other row runs its
    /// secondary marked `⇧↩`; otherwise a beep.
    private func pasteResult() {
        guard let item = model.selectedItem else { NSSound.beep(); return }
        if let card = item.preview?.answer {
            if let pasteText {
                Task { await pasteText(card.rightValue) }
            } else {
                copy(card.rightValue)
            }
            return
        }
        if let index = CommandBarRules.shiftReturnSecondary(item) {
            run(row: model.selection, secondary: index)
        } else {
            NSSound.beep()
        }
    }

    /// Copies with the own-write mark and says so in the action bar.
    func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboardGuard?.markOwnWrite(changeCount: pasteboard.changeCount)
        let shown = text.count > 40 ? String(text.prefix(39)) + "…" : text
        showToast(ActionBarStatus("\(shown) copied", symbol: "checkmark", style: .success))
    }

    private func copySelection() {
        guard let item = model.selectedItem else { NSSound.beep(); return }
        copy(item.preview?.answer?.rightValue ?? item.title)
    }

    func showToast(_ status: ActionBarStatus) {
        model.toast = status
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: NativeMotion.toastDuration)
            guard let self, !Task.isCancelled else { return }
            self.model.toast = nil
        }
    }

    // MARK: Action panel

    /// The ⌘K entries (spec 3.10): primary, secondaries, "Copy as …" for answers, then the
    /// universal actions.
    func actionEntries(for item: CommandItem, row: Int) -> [ActionPanelEntry] {
        var entries: [ActionPanelEntry] = [
            ActionPanelEntry(id: "primary", title: CommandBarRules.primaryTitle(item), symbol: "return", shortcut: ["↩"]) { [weak self] in
                self?.run(row: row, secondary: nil)
            },
        ]
        for (index, secondary) in item.secondary.enumerated() {
            let info = item.secondaryInfo.indices.contains(index) ? item.secondaryInfo[index] : nil
            entries.append(ActionPanelEntry(
                id: "secondary.\(index)", title: secondary.title,
                symbol: CommandBarRules.symbol(for: item, secondary: index),
                shortcut: info?.shortcut ?? (index == 0 ? ["⌘", "↩"] : []),
                role: info?.role ?? .normal) { [weak self] in
                    self?.run(row: row, secondary: index)
                })
        }
        if let card = item.preview?.answer {
            for (index, alternate) in card.alternates.enumerated() {
                entries.append(ActionPanelEntry(id: "alternate.\(index)", title: "Copy as \(alternate.label)",
                                                symbol: "doc.on.doc") { [weak self] in
                    self?.copy(alternate.value)
                })
            }
        }
        entries.append(ActionPanelEntry(id: "copyTitle", title: "Copy title", symbol: "doc.on.doc", shortcut: ["⌘", "C"]) { [weak self] in
            self?.copy(item.title)
        })
        if Self.hasPanePreview(item) {
            entries.append(ActionPanelEntry(id: "details", title: model.detailOpen ? "Hide details" : "Show details",
                                            symbol: "sidebar.right", shortcut: ["⌘", "Y"]) { [weak self] in
                self?.toggleDetail()
            })
        }
        if let usage, Frecency.isRecordable(item) {
            let pinned = usage.records.first { $0.id == item.id }?.pinned ?? false
            entries.append(ActionPanelEntry(id: "favourite", title: pinned ? "Remove from favorites" : "Add to favorites",
                                            symbol: pinned ? "star.slash" : "star") { [weak self] in
                guard let self, let usage = self.usage else { return }
                if !usage.records.contains(where: { $0.id == item.id }) { usage.recordRun(of: item, at: self.now()) }
                usage.setPinned(!pinned, id: item.id)
                self.showToast(ActionBarStatus(pinned ? "Removed from favorites" : "Added to favorites", symbol: "star"))
            })
        }
        return entries
    }

    private func toggleActionPanel() {
        if model.actionPanel.isOpen {
            model.actionPanel.close()
            return
        }
        guard let item = model.selectedItem else { NSSound.beep(); return }
        model.actionPanel.open(actionEntries(for: item, row: model.selection))
    }

    // MARK: Inline controls

    private func focusControl() {
        guard let control = model.selectedItem?.control else { return }
        model.controlFocused = true
        switch control {
        case .slider(let value, _, _, _, _, _): model.controlValue = value
        case .choices(_, let selected, _): model.choiceIndex = selected
        }
    }

    private func adjustControl(_ steps: Double) {
        guard let item = model.selectedItem, let control = item.control else { return }
        switch control {
        case .slider(let value, let range, let step, _, _, _):
            let old = model.controlValue ?? value
            setControlValue(CommandInlineControl.adjusted(old, by: steps, step: step, in: range))
        case .choices(let options, let selected, _):
            guard !options.isEmpty else { return }
            let current = model.choiceIndex ?? selected ?? -1
            pickChoice(min(max(current + (steps < 0 ? -1 : 1), 0), options.count - 1))
        }
    }

    /// One slider change: haptic on a detent, `set` at once, a toast ("Volume 40%").
    private func setControlValue(_ new: Double) {
        guard let item = model.selectedItem, case .slider(let value, let range, _, let detents, let format, let set) = item.control else { return }
        let old = model.controlValue ?? value
        let clamped = min(max(new, range.lowerBound), range.upperBound)
        guard clamped != old else { return }
        if CommandInlineControl.crossesDetent(from: old, to: clamped, detents: detents) { Haptics.tick(.levelChange) }
        model.controlValue = clamped
        set(clamped)
        showToast(ActionBarStatus("\(item.title) \(format(clamped))"))
    }

    private func pickChoice(_ index: Int) {
        guard let item = model.selectedItem, case .choices(let options, let selected, let pick) = item.control,
              options.indices.contains(index), index != (model.choiceIndex ?? selected) else { return }
        model.choiceIndex = index
        pick(index)
        showToast(ActionBarStatus("\(item.title): \(options[index])"))
    }

    // MARK: Keys

    private var keyState: CommandBarKeyState {
        let item = model.selectedItem
        return CommandBarKeyState(
            actionPanelOpen: model.actionPanel.isOpen,
            controlFocused: model.controlFocused,
            emojiGrid: model.selectionInEmojiGrid,
            fieldEmpty: (field?.stringValue ?? model.query).isEmpty,
            fieldHasSelection: (field?.currentEditor()?.selectedRange.length ?? 0) > 0,
            escClearsFirst: settings?.get(.launcherEscClearsFirst) ?? true,
            selectedHasControl: item?.control != nil,
            selectedHasCompletion: item?.completion != nil,
            composing: CommandBarPanel.isComposing(field?.currentEditor()))
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let action = CommandBarKeyMap.action(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                             characters: event.characters, state: keyState)
        return handle(action)
    }

    /// A ⌘-key offered before the main menu: handled only when the key map names a concrete
    /// action, so menu items (⌘Q, ⌘W, ⌘,) and text editing are never swallowed.
    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let action = CommandBarKeyMap.action(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                             characters: event.characters, state: keyState)
        guard Self.claimsKeyEquivalent(action) else { return false }
        return handle(action)
    }

    static func claimsKeyEquivalent(_ action: CommandBarKeyAction) -> Bool {
        action != .passThrough && action != .consume
    }

    /// Performs a key action; false when the field should get the key.
    @discardableResult func handle(_ action: CommandBarKeyAction) -> Bool {
        switch action {
        case .passThrough: return false
        case .consume: break
        case .move(let delta):
            moveSelection(delta)
        case .moveGrid(let dx, let dy):
            guard let range = model.emojiRange else { break }
            select(CommandBarKeyMap.gridMove(from: model.selection, dx: dx, dy: dy, start: range.lowerBound,
                                             count: min(range.count, CommandBarLayout.emojiColumns * CommandBarLayout.emojiRows),
                                             total: model.rows.count))
        case .jumpSection(let delta):
            select(CommandSectioning.sectionJump(from: model.selection, delta: delta, in: model.sections))
        case .runPrimary: run(row: model.selection, secondary: nil)
        case .runSecondary: run(row: model.selection, secondary: 0)
        case .pasteResult: pasteResult()
        case .runVisible(let index): run(row: index, secondary: nil)
        case .toggleActionPanel: toggleActionPanel()
        case .closeActionPanel: model.actionPanel.close()
        case .actionPanelMove(let delta): model.actionPanel.move(delta)
        case .actionPanelRun:
            if !model.actionPanel.runSelected() { NSSound.beep() }
        case .actionPanelBackspace: model.actionPanel.backspace()
        case .actionPanelType(let text): model.actionPanel.type(text)
        case .focusControl: focusControl()
        case .acceptCompletion:
            if let completion = model.selectedItem?.completion { show(prefill: completion) }
        case .leaveControl: model.controlFocused = false
        case .adjustControl(let steps): adjustControl(steps)
        case .closeBar: hide()
        case .toggleDetail: toggleDetail()
        case .copySelection: copySelection()
        case .clearField:
            field?.stringValue = ""
            queryChanged("")
        case .close: fadeOut()
        }
        return true
    }

    private func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        let held = flags.intersection([.command, .option, .control, .shift]) == [.command]
        guard model.commandHeld != held else { return }
        withAnimation(NativeMotion.resolved(NativeMotion.fade, reduceMotion: reduceMotion)) { model.commandHeld = held }
    }

    // MARK: Panel

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func makePanelIfNeeded() -> CommandBarPanel {
        if let panel { return panel }
        let panel = CommandBarPanel()
        panel.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        panel.keyEquivalentHandler = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
        panel.flagsHandler = { [weak self] flags in self?.flagsChanged(flags) }
        panel.closesOnEscape = false   // the Esc ladder is ours
        panel.onClose = { [weak self] in self?.didClose() }

        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 22, weight: .regular)
        field.placeholderString = CommandBarRules.placeholder
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel("Search")
        // The field fills what the chips leave; its placeholder must not push them out.
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let host = NSHostingView(rootView: CommandBarView(model: model, field: field))
        host.sizingOptions = []
        panel.contentView = GlassBackground.make(containing: host, cornerRadius: CommandBarLayout.cornerRadius)
        panel.invalidateShadow()
        self.panel = panel
        self.field = field
        return panel
    }

    private var targetHeight: CGFloat {
        CommandBarLayout.height(model.sections, emojiGrid: model.emojiGridActive, detailOpen: model.detailOpen)
    }

    private func positionOnMouseScreen(_ panel: CommandBarPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let top = CommandBarLayout.topEdge(visible: visible)
        topEdge = top
        panel.setFrame(CommandBarLayout.fittedFrame(x: visible.midX - CommandBarLayout.width / 2, top: top,
                                                    height: targetHeight, visible: visible), display: true)
    }

    /// Panel in (spec 2.4): alpha 0 → 1 in 0.12 s; content scale 0.985 → 1 from the top. The
    /// frame itself is not animated.
    /// The fade is the shared `FloatingPanel` one; the scale is the command bar's own.
    private func animateIn(_ panel: CommandBarPanel) {
        model.entering = !reduceMotion
        panel.orderFrontFading()
        Task { [weak self] in
            guard let self else { return }
            withAnimation(.easeOut(duration: NativeMotion.panelInDuration)) { self.model.entering = false }
        }
    }

    /// Panel out on Esc: the shared `FloatingPanel` fade (0.08 s), then `close()` → `didClose()`.
    private func fadeOut() {
        guard isVisible else { return }
        panel?.dismiss()
    }

    enum ResizeStep: Equatable {
        case none, grow, shrinkLater
    }

    /// Grow at once; shrink only once the rows have been stable for `NativeMotion.shrinkDelay`.
    static func resizeStep(current: CGFloat, target: CGFloat) -> ResizeStep {
        if abs(current - target) < 0.5 { return .none }
        return target > current ? .grow : .shrinkLater
    }

    private func resizePanel() {
        guard let panel, isVisible, !panel.isDismissing else { return }
        resizeTask?.cancel()
        resizeTask = nil
        switch Self.resizeStep(current: panel.frame.height, target: targetHeight) {
        case .none: break
        case .grow: setHeight(targetHeight)
        case .shrinkLater:
            resizeTask = Task { [weak self] in
                try? await Task.sleep(for: NativeMotion.shrinkDelay)
                guard let self, !Task.isCancelled else { return }
                self.setHeight(self.targetHeight)
            }
        }
    }

    /// `NSAnimationContext` 0.16 s ease-out with the top edge fixed; instant under Reduce Motion.
    private func setHeight(_ height: CGFloat) {
        guard let panel else { return }
        let top = topEdge ?? panel.frame.maxY
        let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let frame = visible.map { CommandBarLayout.fittedFrame(x: panel.frame.minX, top: top, height: height, visible: $0) }
            ?? NSRect(x: panel.frame.minX, y: top - height, width: CommandBarLayout.width, height: height)
        guard frame != panel.frame else { return }
        if reduceMotion {
            panel.setFrame(frame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NativeMotion.resizeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        }
    }
}
