import AppKit
import QalmCore
import SwiftUI
import UniformTypeIdentifiers

/// `telemetry.level` (spec 7.1): `normal` (the default) behaves like an ordinary window that others
/// can cover; `floating` stays above other windows.
public enum TelemetryWindowLevel: String, Codable, Sendable, CaseIterable, Equatable {
    case floating, normal

    var windowLevel: NSWindow.Level { self == .floating ? .floating : .normal }
}

public extension SettingKey where Value == TelemetryWindowLevel {
    static var telemetryLevel: SettingKey<TelemetryWindowLevel> { SettingKey<TelemetryWindowLevel>("telemetry.level", default: .normal) }
}

public extension SettingKey where Value == [Double] {
    /// `telemetry.frame`: x, y, width, height of the dashboard window; empty until it has been moved or resized.
    static var telemetryFrame: SettingKey<[Double]> { SettingKey<[Double]>("telemetry.frame", default: []) }
}

/// Owns the dashboard panel (spec 7.1): 960 × 620 pt, resizable down to 760 × 480, non-activating,
/// stays up while the user works. Closing cancels every subscription and releases the SwiftUI tree.
/// The dashboard panel: a titled `FloatingPanel` whose Esc goes to the base `onEscape` hook (export
/// sheet, then filter, then close) whenever the panel is key, whatever view has focus.
@MainActor final class TelemetryPanel: FloatingPanel {}

/// Where the dashboard may sit: fully inside one screen's visible frame.
enum TelemetryFrame {
    /// `frame` moved, and shrunk if need be, so that it lies fully inside the visible frame of the
    /// screen it overlaps most. It never shrinks below `minimum` unless the screen itself is smaller
    /// (then the screen wins). Nil when it overlaps no screen.
    static func clamped(_ frame: NSRect, in screens: [NSRect], minimum: NSSize) -> NSRect? {
        func overlap(_ s: NSRect) -> CGFloat { let i = s.intersection(frame); return i.isNull ? 0 : i.width * i.height }
        guard let visible = screens.max(by: { overlap($0) < overlap($1) }), overlap(visible) > 0 else { return nil }
        var out = frame
        out.size.width = min(max(frame.width, minimum.width), visible.width)
        out.size.height = min(max(frame.height, minimum.height), visible.height)
        out.origin.x = min(max(out.minX, visible.minX), visible.maxX - out.width)
        out.origin.y = min(max(out.minY, visible.minY), visible.maxY - out.height)
        return out
    }
}

@MainActor final class TelemetryWindowController {
    static let defaultSize = NSSize(width: 1040, height: 680)
    static let minimumSize = NSSize(width: 760, height: 480)
    /// Covered for this long before the hub drops to `ambient` (spec 7.6).
    static let coveredDelay: Duration = .seconds(2)

    private let context: AppContext
    private let makeModel: () -> TelemetryModel
    private(set) var panel: TelemetryPanel?
    private var model: TelemetryModel?
    private var observers: [any NSObjectProtocol] = []
    private var coveredTask: Task<Void, Never>?
    private var levelToken: ObservationToken?

    init(context: AppContext, makeModel: @escaping () -> TelemetryModel) {
        self.context = context
        self.makeModel = makeModel
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// The hotkey hides the dashboard only when the user is looking at it; buried under other
    /// windows, on another Space or not key, it is brought forward instead.
    static func shouldHide(isKey: Bool, onActiveSpace: Bool, occlusionVisible: Bool) -> Bool {
        isKey && onActiveSpace && occlusionVisible
    }

    func toggle() {
        guard let panel, panel.isVisible else { show(); return }
        if Self.shouldHide(isKey: panel.isKeyWindow, onActiveSpace: panel.isOnActiveSpace,
                           occlusionVisible: panel.occlusionState.contains(.visible)) {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if let panel, panel.isVisible {
            if !panel.isOnActiveSpace {
                // Come to this Space first, so the panel never takes key on one the user cannot see.
                panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
                panel.makeKeyAndOrderFront(nil)
                DispatchQueue.main.async { [weak panel] in panel?.collectionBehavior = [.fullScreenAuxiliary] }
            } else {
                panel.makeKeyAndOrderFront(nil)
            }
            return
        }
        let model = makeModel()
        model.close = { [weak self] in self?.panel?.dismiss() }   // ✕, Close, Esc: fade and give focus back
        model.save = { [weak self] text, name in self?.save(text: text, suggestedName: name) }
        self.model = model

        let panel = TelemetryPanel(size: Self.defaultSize, resizable: true, titled: true)
        panel.minSize = Self.minimumSize
        panel.closesOnResignKey = false
        // Esc goes through the model (export sheet, then filter, then close); with no model the base closes it.
        panel.closesOnEscape = true
        panel.onEscape = { [weak model] in
            guard let model else { return false }
            model.escape()
            return true
        }
        // An ordinary window: it stays on the Space it was opened on instead of following the user everywhere.
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.level = context.settings.get(.telemetryLevel).windowLevel
        let inset = Self.trafficLightInset(of: panel) ?? TelemetryRootView.trafficLightInset
        panel.setContent(TelemetryRootView(model: model, leadingInset: inset))
        restoreFrame(panel)
        Self.alignTrafficLights(panel)
        panel.onClose = { [weak self] in self?.didClose() }
        levelToken = context.settings.observe(.telemetryLevel) { [weak self] level in self?.panel?.level = level.windowLevel }
        self.panel = panel
        observe(panel)
        model.open()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Right edge of the zoom button plus a margin, so the toolbar starts clear of the three buttons.
    static func trafficLightInset(of panel: NSWindow) -> CGFloat? {
        guard let zoom = panel.standardWindowButton(.zoomButton), zoom.frame.maxX > 0 else { return nil }
        return zoom.frame.maxX + 12
    }

    /// Centres the buttons on the 44 pt toolbar row (the system puts them in a shorter title bar).
    static func alignTrafficLights(_ panel: NSWindow) {
        let height = panel.frame.height
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = panel.standardWindowButton(kind), let parent = button.superview else { continue }
            let target = parent.convert(NSPoint(x: 0, y: height - 22), from: nil).y
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: target - button.frame.height / 2))
        }
    }

    func hide() {
        panel?.close()
    }

    /// Stops everything and drops the window (feature `stop()`).
    func tearDown() {
        hide()
        didClose()
    }

    private func didClose() {
        guard let panel else { return }
        saveFrame(panel)
        coveredTask?.cancel()
        coveredTask = nil
        levelToken?.cancel()
        levelToken = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        model?.shutDown()
        model = nil
        panel.setContent(nil as EmptyView?)
        panel.orderOut(nil)
        self.panel = nil
    }

    // MARK: Frame

    private func restoreFrame(_ panel: FloatingPanel) {
        let stored = context.settings.get(.telemetryFrame)
        if stored.count == 4 {
            let frame = NSRect(x: stored[0], y: stored[1], width: max(stored[2], Self.minimumSize.width),
                               height: max(stored[3], Self.minimumSize.height))
            if let fitted = TelemetryFrame.clamped(frame, in: NSScreen.screens.map(\.visibleFrame), minimum: Self.minimumSize) {
                panel.setFrame(fitted, display: false)
                return
            }
        }
        panel.position(.centeredOnMouseScreen)
    }

    private func saveFrame(_ panel: NSWindow) {
        let f = panel.frame
        context.settings.set(.telemetryFrame, [f.origin.x, f.origin.y, f.size.width, f.size.height].map { Double($0) })
    }

    // MARK: Occlusion (spec 7.6)

    private func observe(_ panel: FloatingPanel) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                self.occlusionChanged(visible: panel.occlusionState.contains(.visible))
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let panel = self?.panel { Self.alignTrafficLights(panel) }
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                self.saveFrame(panel)
            }
        })
    }

    func occlusionChanged(visible: Bool) {
        coveredTask?.cancel()
        coveredTask = nil
        if visible {
            model?.sampler.setCovered(false)
        } else {
            coveredTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.coveredDelay)
                guard !Task.isCancelled else { return }
                self?.model?.sampler.setCovered(true)
            }
        }
    }

    // MARK: Save

    private func save(text: String, suggestedName: String) {
        let savePanel = NSSavePanel()
        savePanel.nameFieldStringValue = suggestedName
        savePanel.canCreateDirectories = true
        let isJSON = suggestedName.hasSuffix(".json")
        if let type = UTType(filenameExtension: isJSON ? "json" : "md") { savePanel.allowedContentTypes = [type] }
        let context = self.context
        SavePanelFlow.present(savePanel) { url in
            SavePanelFlow.write(to: url, notices: context.notices, log: context.log, what: "snapshot") {
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }
}

/// Shows a save panel from one of qalm's non-activating panels so it can actually be used: qalm
/// comes forward first (otherwise the dialog is hidden or gets no keys), the dialog sits above the
/// floating panels, and when it closes the app the user came from gets focus back.
@MainActor struct SavePanelFlow {
    static func present(_ savePanel: NSSavePanel, onURL: @escaping @MainActor @Sendable (URL) -> Void) {
        present(focus: .shared, activate: { NSApp.activate() }, otherWindowOpen: {
            isActivatingWindowOpen(NSApp.windows.map { (isVisible: $0.isVisible, isPanel: $0 is NSPanel) })
        }, show: { done in
            savePanel.level = .modalPanel
            savePanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            savePanel.begin { response in
                done(response == .OK ? savePanel.url : nil)
            }
        }, onURL: onURL)
    }

    /// Whether a window that keeps qalm the active app is open. Panels do not count: qalm's
    /// floating panels never activate it, and the save panel itself is one.
    static func isActivatingWindowOpen(_ windows: [(isVisible: Bool, isPanel: Bool)]) -> Bool {
        windows.contains { $0.isVisible && !$0.isPanel }
    }

    /// The sequence, with every outside effect passed in so a test can run it.
    static func present(focus: FocusReturn, activate: @MainActor () -> Void,
                        otherWindowOpen: @escaping @MainActor @Sendable () -> Bool,
                        show: (@escaping @MainActor @Sendable (URL?) -> Void) -> Void,
                        onURL: @escaping @MainActor @Sendable (URL) -> Void) {
        focus.recordBeforeOpening()
        activate()
        show { url in
            if let url { onURL(url) }
            focus.windowClosed(otherWindowOpen: otherWindowOpen())
        }
    }

    /// Runs `body`; a failure is logged and shown as a notice, so a save never fails silently.
    static func write(to url: URL, notices: any NoticePresenting, log: Log, what: String, _ body: () throws -> Void) {
        do { try body() } catch {
            log.error("Saving the \(what) failed: \(error.localizedDescription)", category: "telemetry")
            notices.show(Notice(id: "telemetry.saveFailed", title: "Could not save",
                                message: "qalm could not save \(url.lastPathComponent). Pick another place and try again."))
        }
    }
}

/// The spec card window (spec 10.9): a preview of the PNG with Copy and Save.
@MainActor final class SpecCardController {
    private let context: AppContext
    private let pasteboard: any PasteboardWriting
    private var panel: FloatingPanel?

    init(context: AppContext, pasteboard: any PasteboardWriting) {
        self.context = context
        self.pasteboard = pasteboard
    }

    func show(data: SpecCardData) {
        hide()
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard let png = SpecCardRenderer.png(for: data, colorScheme: dark ? .dark : .light) else {
            context.notices.show(Notice(id: "telemetry.specCardFailed", title: "Spec card",
                                        message: "qalm could not render the card.", actions: []))
            return
        }
        let panel = FloatingPanel(size: NSSize(width: 880, height: 600))
        panel.closesOnResignKey = false
        panel.setContent(SpecCardPanelView(
            png: png,
            copy: { [pasteboard] in pasteboard.write(png: png) },
            save: { [weak self] in self?.save(png) },
            close: { [weak self] in self?.hide() }))
        panel.onClose = { [weak self] in self?.panel = nil }
        self.panel = panel
        panel.show(.centeredOnMouseScreen)
    }

    func hide() {
        panel?.setContent(nil as EmptyView?)
        panel?.close()
        panel = nil
    }

    private func save(_ png: Data) {
        let savePanel = NSSavePanel()
        savePanel.nameFieldStringValue = SpecCardRenderer.fileName(date: Date())
        savePanel.allowedContentTypes = [.png]
        let context = self.context
        SavePanelFlow.present(savePanel) { url in
            SavePanelFlow.write(to: url, notices: context.notices, log: context.log, what: "spec card") {
                try png.write(to: url, options: .atomic)
            }
        }
    }
}

struct SpecCardPanelView: View {
    var png: Data
    var copy: () -> Void
    var save: () -> Void
    var close: () -> Void

    var body: some View {
        NativePanel(title: "Spec card", footer: PanelFooter(context: "1600 × 900 PNG · no identifiers")) {
            VStack(spacing: 12) {
                if let image = NSImage(data: png) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                        .accessibilityLabel("Preview of the spec card")
                }
                HStack {
                    Button("Close") { close() }.buttonStyle(.bordered)
                    Spacer()
                    Button("Copy") { copy() }.buttonStyle(.bordered)
                    Button("Save…") { save() }.buttonStyle(.borderedProminent)
                }
            }
            .padding(NativeMetrics.padding)
        }
    }
}
