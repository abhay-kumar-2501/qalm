import AppKit
import QalmCore
import SwiftUI

/// The trackpad scale (spec section 9): ⌃⌥S opens a small panel that reads the force of a
/// resting finger plus an object, tares, stabilises and calibrates. It is a novelty with honest
/// limits (`ScaleLimits`), never an instrument.
///
/// The force stream is subscribed only while the panel is on screen (9.4); the session owns the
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
        AnyView(ScaleSettingsView(settings: context.settings, openScale: { [weak self] in self?.show() }))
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

/// Owns the panel. The panel is created when shown and released when closed.
@MainActor final class ScalePanelController {
    private let context: AppContext
    private let session: ScaleSession
    private var panel: FloatingPanel?
    private var powerToken: ObservationToken?
    private var pointerAtOpen: CGPoint = .zero
    private var placedExactly = false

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
        pointerAtOpen = NSEvent.mouseLocation
        placedExactly = false
        session.open()
        let panel = FloatingPanel(size: NSSize(width: ScalePanelView.panelSize.width, height: ScalePanelView.panelSize.height))
        panel.closesOnResignKey = false      // the pointer leaves it on purpose; Esc and ⌃⌥S close it
        let actions = ScalePanelActions(
            copy: { [weak self] text in self?.copy(text) },
            close: { [weak self] in self?.close() },
            zoneCenter: { [weak self] center in self?.placeUnderPointer(zoneCenter: center) })
        panel.setContent(ScalePanelView(session: session, actions: actions))
        panel.onClose = { [weak self] in self?.panelClosed() }
        self.panel = panel
        // A first guess from the fixed layout; the zone reports its real centre once laid out.
        placeUnderPointer(zoneCenter: ScalePanelView.firstGuessZoneCenter)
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

    /// The window moves, not the pointer (9.4): put the landing zone's centre under the pointer.
    private func placeUnderPointer(zoneCenter: CGPoint) {
        guard let panel, !placedExactly else { return }
        let screen = NSScreen.screens.first { NSMouseInRect(pointerAtOpen, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let origin = ScalePlacement.origin(pointer: pointerAtOpen, zoneCenter: zoneCenter,
                                           panelSize: panel.frame.size, visible: visible)
        panel.setFrameOrigin(origin)
        // The first call is the guess; a real measurement (any other centre) is final.
        if zoneCenter != ScalePanelView.firstGuessZoneCenter { placedExactly = true }
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        context.pasteboardGuard.markOwnWrite(changeCount: pasteboard.changeCount)
    }
}

/// Settings > Scale: calibration status, units, the over-range limit, the honest limits and the
/// steps of the physical test.
struct ScaleSettingsView: View {
    let settings: any SettingsStoring
    let openScale: () -> Void
    @State private var calibration: ScaleCalibration?
    @State private var unit: ScaleUnit = .grams
    @State private var maxRaw: Double = ScaleConfig().maxRaw
    @State private var historyCount = 0

    var body: some View {
        Form {
            Section("Calibration") {
                if let calibration {
                    LabeledContent("Gain", value: String(format: "%.3f", calibration.gain))
                    LabeledContent("Error", value: String(format: "± %.1f g over the calibrated range", calibration.worstResidual))
                    LabeledContent("Made", value: calibration.date.formatted(date: .abbreviated, time: .shortened))
                    if calibration.needsRecheck(currentBuild: ScaleSession.currentOSBuild()) {
                        Text("Made on another macOS build. Re-check it with a known mass.").foregroundStyle(.orange)
                    }
                    Button("Clear calibration") {
                        settings.set(ScaleSettings.calibration, nil)
                        self.calibration = nil
                    }
                } else {
                    Text("Not calibrated. Open the scale and press C.").foregroundStyle(.secondary)
                }
                Button("Open the scale") { openScale() }
            }
            Section("Display") {
                Picker("Unit", selection: $unit) {
                    ForEach(ScaleUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: unit) { _, new in settings.set(ScaleSettings.unit, new) }
                Stepper(value: $maxRaw, in: 50...1000, step: 50) {
                    LabeledContent("Over-range limit", value: String(format: "%.0f g raw", maxRaw))
                }
                .onChange(of: maxRaw) { _, new in settings.set(ScaleSettings.maxRaw, new) }
                Text("Conservative until the sensor's saturation is measured with a known weight.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("History") {
                LabeledContent("Logged readings", value: "\(historyCount)")
                Button("Clear history") {
                    settings.set(ScaleSettings.history, [])
                    historyCount = 0
                }
                .disabled(historyCount == 0)
                Text("Kept on this Mac only, up to \(ScaleSession.historyLimit) readings. Written only when you log, rename, delete or clear.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Testing it with a known weight") {
                Text("1. Open the scale (⌃⌥S), choose More > Sensor check, then rest a finger on a corner of the trackpad: frames should arrive and report grams.")
                Text("2. Press C and calibrate with a coin from the list (a US nickel is 5 g). Place it twice when asked.")
                Text("3. Choose More > Check with a known mass, pick the coin, place it, and compare. Two nickels should read 10 g within 1.5 g; four, 20 g within 2.5 g.")
                Text("4. Compare 50 g, 100 g and 200 g against a kitchen scale and note the error in the release check.")
            }
            .font(.caption)
            Section("Limits") {
                ForEach(ScaleLimits.points, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            calibration = settings.get(ScaleSettings.calibration)
            unit = settings.get(ScaleSettings.unit)
            maxRaw = settings.get(ScaleSettings.maxRaw)
            historyCount = settings.get(ScaleSettings.history).count
        }
    }
}
