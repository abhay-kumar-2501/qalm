import AppKit
import QalmCore
import SwiftUI

/// The trackpad scale (spec section 9): ⌃⌥S opens a small panel. A finger rests on the empty
/// pad, its force becomes the zero, and an item set down beside it reads as the rise. A rough
/// estimate with honest limits (`ScaleLimits`), never an instrument.
///
/// The force stream is subscribed only while the panel is on screen; the session owns the
/// subscription and the feature owns nothing that runs while the panel is closed.
@MainActor public final class ScaleFeature: FeatureModule {
    public static let id: FeatureID = .scale
    static let hotkeyID: HotkeyID = "scale.toggle"

    private let context: AppContext
    private var session: ScaleSession?
    private var controller: ScalePanelController?
    private var provider: ScaleCommandProvider?
    private var menuTargets: [ScaleMenuAction] = []

    public init(context: AppContext) {
        self.context = context
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.hotkeyID, title: "Trackpad scale", feature: .scale,
                             defaultCombo: KeyCombo(keyCode: KeyCode.s, modifiers: [.control, .option])),
            handler: { [weak self] in self?.toggle() })
    }

    public func start() {
        guard session == nil else { return }
        let session = ScaleSession(
            force: context.force, settings: context.settings,
            haptic: { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) })
        self.session = session
        controller = ScalePanelController(context: context, session: session)
        provider = ScaleCommandProvider(open: { [weak self] in self?.show() })
    }

    public func stop() {
        controller?.tearDown()
        controller = nil
        session = nil
        provider = nil
        menuTargets = []
    }

    public var commandProviders: [any CommandProvider] { provider.map { [$0] } ?? [] }

    public func makeSettingsView() -> AnyView? {
        AnyView(ScaleSettingsView(store: CalibrationStore(settings: context.settings, force: context.force,
                                                          model: CalibrationStore.hardwareModel()),
                                  settings: context.settings, openScale: { [weak self] in self?.show() }))
    }

    public func menuItems() -> [NSMenuItem] {
        // Always opens (never closes): a menu click means "show me".
        let action = ScaleMenuAction { [weak self] in self?.show() }
        menuTargets = [action]
        let item = NSMenuItem(title: "Trackpad Scale", action: #selector(ScaleMenuAction.run), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        item.image = NSImage(systemSymbolName: "scalemass", accessibilityDescription: nil)
        MenuShortcut.decorate(item, hotkey: Self.hotkeyID, registry: context.hotkeys)
        return [item]
    }

    func toggle() { controller?.toggle() }
    func show() { controller?.show() }
}

/// "scale", "weigh" or "trackpad" in the command bar.
@MainActor final class ScaleCommandProvider: CommandProvider {
    let id = "scale.open"
    let feature: FeatureID = .scale
    private let open: () -> Void

    init(open: @escaping () -> Void) { self.open = open }

    static let keywords = ["scale", "weigh", "trackpad scale", "trackpad", "calibrate scale"]

    static func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard query.count >= 2 else { return false }
        return keywords.contains { $0.hasPrefix(query) }
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let items: [CommandItem]
        if Self.matches(query.text) {
            let open = self.open
            items = [CommandItem(id: "\(id):open", title: "Trackpad Scale", subtitle: "Weigh small objects on the trackpad (⌃⌥S)",
                                 icon: .symbol("scalemass"), score: 0.9,
                                 action: { context in
                                     context.host.hide()
                                     open()
                                     return .dismiss
                                 })]
        } else {
            items = []
        }
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }
}

@MainActor final class ScaleMenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}


/// The scale's window: a `FloatingPanel` whose Esc cancels calibration first, and which closes
/// on ⌘W whatever has focus.
@MainActor final class ScalePanel: FloatingPanel {
    /// Returns true when it handled Esc (calibration was up); otherwise the panel closes.
    var onEscape: (() -> Bool)?

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() == true { return }
        super.cancelOperation(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Owns the panel. The panel is created when shown and released when closed.
@MainActor final class ScalePanelController {
    private let context: AppContext
    private let session: ScaleSession
    private var panel: ScalePanel?
    private var powerToken: ObservationToken?

    init(context: AppContext, session: ScaleSession) {
        self.context = context
        self.session = session
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show() {
        guard !isVisible else { return }
        let pointer = NSEvent.mouseLocation
        session.open()
        let size = ScalePanelView.panelSize
        let panel = ScalePanel(size: NSSize(width: size.width, height: size.height))
        panel.closesOnResignKey = false      // the pointer leaves it on purpose; Esc, ⌘W, ✕ and ⌃⌥S close it
        panel.onEscape = { [weak self] in self?.session.escape() ?? false }
        let actions = ScalePanelActions(
            copy: { [weak self] text in self?.copy(text) },
            close: { [weak self] in self?.close() },
            openSettings: { [weak self] in
                self?.close()
                self?.context.navigator.openSettings(.sensors)
            })
        panel.setContent(ScalePanelView(session: session, actions: actions))
        panel.onClose = { [weak self] in self?.panelClosed() }
        self.panel = panel
        place(panel, under: pointer)
        panel.makeKeyAndOrderFront(nil)
        powerToken = context.power.observe { [weak self] in
            guard let self, self.context.power.isScreenAsleepOrLocked else { return }
            self.close()
        }
    }

    func close() {
        panel?.close()
        // `onClose` fires only when the panel was visible; make sure the stream stops anyway.
        panelClosed()
    }

    func tearDown() {
        close()
        panel?.setContent(nil as EmptyView?)
        panel = nil
    }

    private func panelClosed() {
        powerToken?.cancel()
        powerToken = nil
        session.close()
    }

    /// The window moves, not the pointer: the panel's centre opens under the pointer, so a
    /// resting finger's stray clicks land in the panel rather than the app below.
    private func place(_ panel: NSPanel, under pointer: CGPoint) {
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(ScalePlacement.origin(pointer: pointer, zoneCenter: CGPoint(x: size.width / 2, y: size.height / 2),
                                                   panelSize: size, visible: visible))
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        context.pasteboardGuard.markOwnWrite(changeCount: pasteboard.changeCount)
    }
}

/// Where the panel opens: the window moves, not the pointer, so the landing zone sits under it.
public enum ScalePlacement {
    /// Bottom-left origin for a panel of `panelSize` whose landing zone centre (in panel
    /// coordinates, bottom-left origin) should sit at `pointer`, kept inside `visible`.
    public static func origin(pointer: CGPoint, zoneCenter: CGPoint, panelSize: CGSize, visible: CGRect) -> CGPoint {
        var x = pointer.x - zoneCenter.x
        var y = pointer.y - zoneCenter.y
        x = min(max(x, visible.minX), max(visible.minX, visible.maxX - panelSize.width))
        y = min(max(y, visible.minY), max(visible.minY, visible.maxY - panelSize.height))
        return CGPoint(x: x, y: y)
    }
}

/// Settings > Scale: this Mac's calibration, the unit and the honest limits.
struct ScaleSettingsView: View {
    let store: CalibrationStore
    let settings: any SettingsStoring
    let openScale: () -> Void
    @State private var record: CalibrationRecord?
    @State private var unit: ScaleUnit = .grams

    var body: some View {
        Form {
            Section("Calibration") {
                if let record {
                    LabeledContent("This Mac", value: "Calibrated with \(record.reference)")
                    LabeledContent("Correction", value: String(format: "× %.2f", record.gain))
                    LabeledContent("Made", value: record.date.formatted(date: .abbreviated, time: .shortened))
                    Button("Reset calibration") {
                        store.reset()
                        self.record = store.record
                    }
                } else {
                    Text("Not calibrated. Readings use the trackpad's own grams. Open the scale and choose Calibrate… to correct them with a known weight.")
                        .foregroundStyle(.secondary)
                }
                Button("Open the scale") { openScale() }
            }
            Section("Display") {
                Picker("Unit", selection: $unit) {
                    ForEach(ScaleUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: unit) { _, new in settings.set(ScaleSettings.unit, new) }
            }
            Section(ScaleLimits.title) {
                ForEach(ScaleLimits.points, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            record = store.record
            unit = settings.get(ScaleSettings.unit)
        }
    }
}
