import AppKit
import QalmCore
import SwiftUI

/// Clipboard history: a pasteboard change-count monitor, an on-disk history and a searchable
/// panel on ⌃⌥V (spec 2.1; Excel keeps its own ⌃⌥V through pass-through). Reads the pasteboard; writes it only when the user picks an item.
@MainActor public final class ClipboardFeature: FeatureModule {
    public static let id: FeatureID = .clipboard

    /// The user's own additions. Password managers (`ClipboardFilter.defaultExcludedBundleIDs`)
    /// are always excluded on top of this list.
    static let excludedBundleIDsKey = SettingKey<[String]>("clipboard.excludedBundleIDs", default: [])
    static let maxItemsKey = SettingKey<Int>("clipboard.maxItems", default: ClipboardLimits.maxUnpinned)
    /// Days an unpinned item is kept after its last use; 0 keeps it until the count cap evicts it.
    static let maxAgeDaysKey = SettingKey<Int>("clipboard.maxAgeDays", default: ClipboardRetention.defaultDays)
    /// Opt-in (default off): page title and icon of a copied link, fetched from the site when
    /// the link has been selected in the panel for 400 ms (design spec 6.3).
    static let linkIconsKey = SettingKey<Bool>("clipboard.linkIcons", default: false)
    static let linkIconsCaption = "Fetches the page title and icon from the site when you look at a copied link."
    /// "Pause Clipboard History": nothing is recorded until resumed. Kept across launches, and
    /// shown in the menu and the panel, so a pause is never forgotten silently.
    static let unreadableIndexMessage = "Clipboard history couldn't be read; older items were set aside."
    static let pausedKey = SettingKey<Bool>("clipboard.paused", default: false)

    private let context: AppContext
    private let pasteboard: any PasteboardAccess
    private let storeDirectory: URL

    private var store: ClipboardStore?
    private var monitor: ClipboardMonitor?
    private var controller: ClipboardPanelController?
    private var provider: ClipboardCommandProvider?

    public convenience init(context: AppContext) {
        self.init(context: context, pasteboard: SystemPasteboard(),
                  storeDirectory: context.settingsDirectory.appendingPathComponent("Clipboard", isDirectory: true))
    }

    init(context: AppContext, pasteboard: any PasteboardAccess, storeDirectory: URL) {
        self.context = context
        self.pasteboard = pasteboard
        self.storeDirectory = storeDirectory
        context.hotkeys.declare(
            HotkeyDescriptor(id: "clipboard.history", title: "Clipboard history", feature: .clipboard,
                             defaultCombo: KeyCombo(keyCode: KeyCode.v, modifiers: [.control, .option]))
        ) { [weak self] in
            self?.monitor?.tick()   // an idle-rate poll may not have seen the latest copy yet
            self?.store?.pruneExpired()
            self?.controller?.toggle()
        }
    }

    // MARK: FeatureModule

    public func start() {
        guard store == nil else { return }
        var limits = ClipboardStoreLimits()
        limits.maxUnpinned = max(10, context.settings.get(Self.maxItemsKey))
        limits.maxAge = ClipboardRetention.maxAge(days: context.settings.get(Self.maxAgeDaysKey))
        let store = ClipboardStore(directory: storeDirectory, limits: limits, log: context.log,
                                   indexWriteDelay: Self.indexWriteDelay)
        let pasteboard = self.pasteboard
        store.clipboardFileURLs = { pasteboard.fileURLs() }
        store.load()
        if store.indexWasUnreadable {
            context.notices.show(Notice(id: "clipboard.indexUnreadable", title: "Clipboard history",
                                        message: Self.unreadableIndexMessage, symbol: "exclamationmark.triangle"))
        }
        let settings = context.settings
        let monitor = ClipboardMonitor(
            pasteboard: pasteboard, store: store, pasteboardGuard: context.pasteboardGuard,
            power: context.power,
            excludedBundleIDs: { settings.get(Self.excludedBundleIDsKey) },
            frontmostApp: {
                guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
                return SourceApp(bundleID: app.bundleIdentifier, name: app.localizedName)
            },
            observeActivations: Self.observeAppActivations,
            idleSeconds: { Self.systemIdleSeconds() },
            pipeline: BackgroundCapturePipeline(),
            log: context.log)
        let controller = ClipboardPanelController(context: context, store: store, pasteboard: pasteboard,
                                                  clear: { [weak self] in await self?.confirmAndClear() })
        controller.isPaused = { settings.get(Self.pausedKey) }
        controller.setPaused = { [weak self] paused in self?.setPaused(paused) }
        monitor.setPaused(settings.get(Self.pausedKey))
        monitor.onTooLarge = { [weak controller] in controller?.noteTooLarge() }
        let provider = ClipboardCommandProvider(
            open: { [weak controller, weak monitor, weak store] target in
                monitor?.tick()
                store?.pruneExpired()
                controller?.show(target: target)
            },
            clear: { [weak self] in await self?.confirmAndClear() })
        self.store = store
        self.monitor = monitor
        self.controller = controller
        self.provider = provider
        context.commandBar.register(provider)
        registerVerbs()
        monitor.start()
    }

    public func stop() {
        context.verbs.unregisterAll(for: .clipboard)
        monitor?.stop()
        monitor = nil
        store?.flushPendingIndexWrite()
        context.commandBar.unregister(providerID: ClipboardCommandProvider.providerID)
        provider = nil
        controller?.tearDown()
        controller = nil
        store = nil
    }

    public var commandProviders: [any CommandProvider] { provider.map { [$0] } ?? [] }

    public func makeSettingsView() -> AnyView? {
        AnyView(ClipboardSettingsView(
            store: store,
            settings: context.settings,
            clear: { [weak self] in await self?.confirmAndClear() }))
    }

    public func menuItems() -> [NSMenuItem] {
        guard store != nil else { return [] }
        let open = ActionMenuItem(title: "Clipboard History", symbol: "doc.on.clipboard") { [weak self] in
            self?.monitor?.tick()
            self?.store?.pruneExpired()
            self?.controller?.show()
        }
        let paused = isPaused
        let pause = ActionMenuItem(title: paused ? "Resume Clipboard History" : "Pause Clipboard History",
                                   symbol: paused ? "play.circle" : "pause.circle") { [weak self] in
            self?.setPaused(!paused)
        }
        let clear = ActionMenuItem(title: "Clear Clipboard History…", symbol: "trash") { [weak self] in
            Task { @MainActor in await self?.confirmAndClear() }
        }
        return [open, pause, clear]
    }

    // MARK: Pause

    var isPaused: Bool { context.settings.get(Self.pausedKey) }

    /// From the menu or the panel button: stores the choice, stops or restarts the monitor, and
    /// updates an open panel.
    func setPaused(_ paused: Bool) {
        context.settings.set(Self.pausedKey, paused)
        monitor?.setPaused(paused)
        controller?.model?.isPaused = paused
    }

    /// App activations from `NSWorkspace`, for source attribution at copy time.
    static func observeAppActivations(_ handler: @escaping @MainActor (SourceApp?) -> Void) -> ObservationToken {
        let center = NSWorkspace.shared.notificationCenter
        nonisolated(unsafe) let observer = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                          object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let source = app.map { SourceApp(bundleID: $0.bundleIdentifier, name: $0.localizedName) }
            MainActor.assumeIsolated { handler(source) }
        }
        return ObservationToken { center.removeObserver(observer) }
    }

    // MARK: Verbs (3.7, 10B.3)

    /// `clipboard.clearHistory`: the unpinned history, as in the command. `destructive`, so an
    /// Automation asks for trust before running it; the verb itself never asks (3.7).
    private func registerVerbs() {
        context.verbs.register(Verb(
            id: Self.clearHistoryVerbID, title: "Clear clipboard history", feature: .clipboard,
            effect: .destructive,
            describe: { [weak self] _ in
                guard let store = self?.store else { return "Clipboard history is off." }
                let count = store.unpinnedCount
                return count == 0 ? "Nothing to clear: no unpinned clipboard items."
                    : "Delete \(count) unpinned clipboard item\(count == 1 ? "" : "s"); pinned items stay."
            },
            run: { [weak self] _, _ in
                guard let store = self?.store else { return .failed("feature is off") }
                let count = store.unpinnedCount
                store.clearUnpinned()
                return .done("Cleared \(count) item\(count == 1 ? "" : "s").")
            }))
    }

    static let clearHistoryVerbID = "clipboard.clearHistory"

    /// Index writes coalesce for this long, so a burst of copies costs one rewrite.
    static let indexWriteDelay: TimeInterval = 0.5

    /// Seconds since the last keyboard or mouse input. A read-only query, not an event tap.
    static func systemIdleSeconds() -> TimeInterval? {
        guard let any = CGEventType(rawValue: ~0) else { return nil }
        let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    // MARK: Actions

    func confirmAndClear() async {
        guard let store else { return }
        let removable = store.unpinnedCount
        guard removable > 0 else { return }
        let ok = await context.confirm.confirm(ConfirmationRequest(
            title: "Clear clipboard history?",
            message: "This deletes \(removable) unpinned clipboard item\(removable == 1 ? "" : "s") from this Mac. Pinned items stay.",
            detail: nil, confirmTitle: "Clear History", style: .destructive))
        guard ok else { return }
        self.store?.clearUnpinned()
    }
}

/// An `NSMenuItem` that runs a closure.
@MainActor private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, symbol: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

/// Command bar entries: open the panel, clear the history.
@MainActor final class ClipboardCommandProvider: CommandProvider {
    static let providerID = "clipboard"
    let id = ClipboardCommandProvider.providerID
    let feature: FeatureID = .clipboard

    private let open: (NSRunningApplication?) -> Void
    private let clear: () async -> Void

    init(open: @escaping (NSRunningApplication?) -> Void, clear: @escaping () async -> Void) {
        self.open = open
        self.clear = clear
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        var items: [CommandItem] = []
        if !text.isEmpty {
            if let m = FuzzyMatcher.score(query: text, candidate: "Clipboard History") {
                items.append(CommandItem(
                    id: "clipboard:open", title: "Clipboard History", subtitle: "Search what you copied",
                    icon: .symbol("doc.on.clipboard"), score: m.score * 0.9,
                    action: { [open] ctx in
                        let target = ctx.targetApp
                        ctx.host.hide()
                        open(target)
                        return .dismiss
                    }))
            }
            if let m = FuzzyMatcher.score(query: text, candidate: "Clear Clipboard History") {
                items.append(CommandItem(
                    id: "clipboard:clear", title: "Clear Clipboard History", subtitle: "Keeps pinned items",
                    icon: .symbol("trash"), score: m.score * 0.8,
                    action: { [clear] ctx in
                        ctx.host.hide()
                        await clear()
                        return .dismiss
                    }))
            }
        }
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }
}

struct ClipboardSettingsView: View {
    let store: ClipboardStore?
    let settings: any SettingsStoring
    let clear: () async -> Void

    @State private var excluded: [String] = []
    @State private var linkIcons = false
    @State private var maxAgeDays = ClipboardRetention.defaultDays

    var body: some View {
        Form {
            if let store {
                Section("History") {
                    LabeledContent("Items", value: "\(store.items.count) (\(store.pinnedCount) pinned)")
                    LabeledContent("Disk used", value: ByteCountFormatter.string(
                        fromByteCount: Int64(store.totalBytes), countStyle: .file))
                    Picker("Keep unpinned items for", selection: $maxAgeDays) {
                        ForEach(ClipboardRetention.choices, id: \.self) { days in
                            Text(ClipboardRetention.title(days: days)).tag(days)
                        }
                    }
                    .onChange(of: maxAgeDays) { _, days in
                        settings.set(ClipboardFeature.maxAgeDaysKey, days)
                        store.limits.maxAge = ClipboardRetention.maxAge(days: days)
                        store.pruneExpired()
                    }
                    Text("Counted from when an item was last copied or used. Pinned items stay until you unpin them. Clipboard history is never included in backups.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Clear History…", role: .destructive) { Task { await clear() } }
                        .disabled(store.unpinnedCount == 0)
                }
            } else {
                Text("Clipboard history is switched off. Use the switch at the top of this page to turn it on.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Page titles and icons for links", isOn: $linkIcons)
                    .onChange(of: linkIcons) { _, on in settings.set(ClipboardFeature.linkIconsKey, on) }
                Text(ClipboardFeature.linkIconsCaption)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Never record from these apps") {
                Text("Passwords, Keychain Access, 1Password, Bitwarden, KeePassXC, Dashlane, Enpass and other password managers are always excluded.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(excluded, id: \.self) { id in
                    HStack {
                        Text(AppNames.name(for: id))
                        Spacer()
                        Button("Remove") {
                            excluded.removeAll { $0 == id }
                            settings.set(ClipboardFeature.excludedBundleIDsKey, excluded)
                        }
                    }
                }
                Button("Add App…") {
                    let hidden = ClipboardFilter.defaultExcludedBundleIDs
                    let picked = AppNames.pick(adding: excluded, prompt: "Never Record")
                    excluded = picked.filter { !hidden.contains($0) }
                    settings.set(ClipboardFeature.excludedBundleIDsKey, excluded)
                }
            }
            Section {
                Text("Items marked as concealed or transient by their app, such as passwords from password managers, are never recorded. Neither is text that looks like an API key, token or private key.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            excluded = settings.get(ClipboardFeature.excludedBundleIDsKey)
                .filter { !ClipboardFilter.defaultExcludedBundleIDs.contains($0) }
            maxAgeDays = settings.get(ClipboardFeature.maxAgeDaysKey)
            linkIcons = settings.get(ClipboardFeature.linkIconsKey)
        }
    }
}
