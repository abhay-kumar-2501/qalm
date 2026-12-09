import AppKit
import ApplicationServices
import QalmCore
import SwiftUI

/// The picker's window: a non-activating `FloatingPanel`, so the target app stays frontmost and
/// its window stays focused. Keys are read only here, in the panel's own `sendEvent`.
final class SnapPickerPanel: FloatingPanel {
    /// Returns true when the key was used.
    var onKey: (@MainActor (PickerKey) -> Bool)?

    init() {
        super.init(size: SnapPickerView.size)
        closesOnEscape = false            // Esc reverts through the controller
        closesOnResignKey = true
        isMovableByWindowBackground = false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let key = Self.key(for: event), onKey?(key) == true { return }
        super.sendEvent(event)
    }

    static func key(for event: NSEvent) -> PickerKey? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch Int(event.keyCode) {
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        case 36, 76: return .returnKey
        case 53: return .escape
        case 49: return .space
        case 48: return .tab(backward: flags.contains(.shift))
        case 51: return .backspace
        case 40 where flags.contains(.command): return .commandK
        default: break
        }
        guard flags.isDisjoint(with: [.command, .control]), let chars = event.characters, chars.count == 1,
              chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
        else { return nil }
        return .character(chars)
    }
}

/// Shows and hides the picker.
@MainActor protocol SnapPickerPresenting: AnyObject {
    /// `near` is the target window's AX frame; the panel is centred on its display, 62% up.
    func show(_ controller: SnapPickerController, near frame: CGRect?)
    func hide()
    var isVisible: Bool { get }
}

@MainActor final class SnapPickerPresenter: SnapPickerPresenting {
    private var panel: SnapPickerPanel?
    private var controller: SnapPickerController?

    init() {}

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(_ controller: SnapPickerController, near frame: CGRect?) {
        self.controller = controller
        Task { await WallpaperThumbnails.shared.forgetFailures() }
        let panel = self.panel ?? SnapPickerPanel()
        self.panel = panel
        panel.onKey = { [weak controller] key in controller?.handle(key) ?? false }
        panel.onClose = { [weak self] in self?.panelDidClose() }
        panel.setContent(SnapPickerView(
            state: controller.state,
            onTile: { [weak controller] kind in controller?.apply(kind.command) },
            onHoverTile: { [weak controller] kind in
                if kind != nil, controller?.state.hoveredTile != kind { Haptics.tick(.alignment) }
                controller?.hover(tile: kind)
            },
            onLayout: { [weak controller] name in controller?.applyLayout(name) },
            onHoverLayout: { [weak controller] name in controller?.hover(layout: name) },
            onDisplay: { [weak controller] index in controller?.moveToDisplay(index) },
            onSave: { [weak controller] in controller?.beginSave() }))
        panel.setContentSize(SnapPickerView.size)
        position(panel, near: frame)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel?.close()
        release()
    }

    private func panelDidClose() {
        controller?.panelClosed()
        release()
    }

    private func release() {
        controller = nil
        panel?.onKey = nil
        panel?.onClose = nil
        panel?.setContent(nil as EmptyView?)
        panel = nil
    }

    /// Centred on the target window's display, 62% up (the `FloatingPanel` placement).
    private func position(_ panel: NSPanel, near frame: CGRect?) {
        let screens = NSScreen.screens
        guard let primary = screens.first?.frame else { return }
        var screen: NSScreen? = NSScreen.main
        if let frame {
            let cocoa = GhostGeometry.cocoaRect(fromAX: frame, primaryHeight: primary.height)
            let centre = CGPoint(x: cocoa.midX, y: cocoa.midY)
            screen = screens.first { $0.frame.contains(centre) } ?? screen
        }
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        var origin = CGPoint(x: visible.midX - size.width / 2, y: visible.minY + visible.height * 0.62 - size.height / 2)
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        panel.setFrameOrigin(origin)
    }
}

/// The target app's windows through Accessibility.
@MainActor final class LivePickerWindows: PickerWindowSourcing {
    func windows(of pid: pid_t?) -> (windows: [PickerWindow], focusedIndex: Int?) {
        guard let pid = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else { return ([], nil) }
        let app = AX.application(pid)
        let focused = LiveWindowProvider().focusedWindow(of: pid)
        var result: [PickerWindow] = []
        var focusedIndex: Int?
        for element in AX.elements(app, kAXWindowsAttribute) {
            guard AX.string(element, kAXRoleAttribute) == kAXWindowRole,
                  AX.string(element, kAXSubroleAttribute) == kAXStandardWindowSubrole,
                  AX.bool(element, kAXMinimizedAttribute) != true else { continue }
            let window = AXWindow(element: element, pid: pid, app: app)
            if let focused, focused.isSameWindow(as: window) { focusedIndex = result.count }
            result.append(PickerWindow(window: window, title: AX.string(element, kAXTitleAttribute) ?? ""))
        }
        if focusedIndex == nil, let focused {
            // A focused dialog or untitled window the list skipped: still the target.
            result.insert(PickerWindow(window: focused, title: ""), at: 0)
            focusedIndex = 0
        }
        return (result, focusedIndex)
    }

    func focus(_ window: any SnappableWindow, pid: pid_t?) {
        guard let window = window as? AXWindow else { return }
        AX.focusWithinApp(window.element)
    }

    func appInfo(pid: pid_t?) -> (name: String, bundlePath: String?) {
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) } ?? NSWorkspace.shared.frontmostApplication
        return (app?.localizedName ?? "Window", app?.bundleURL?.path)
    }
}
