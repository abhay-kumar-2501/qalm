import AppKit
import QalmCore
import SwiftUI

/// "Copied. Press ⌘V to paste." after picking an item without Accessibility. The history panel
/// has already closed, so ⌘V goes to the user's app; this notice never becomes key and never
/// activates qalm, it only offers the way to turn on auto-paste. It hides by itself.
@MainActor final class ClipboardNotice {
    static let message = "Copied. Press ⌘V to paste."
    static let explanation = "To paste for you, qalm needs Accessibility permission."
    static let actionTitle = "Open Accessibility Settings"
    static let duration: Duration = .seconds(6)

    private var panel: NoticePanel?
    private var hideTask: Task<Void, Never>?

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Shows the notice near the bottom of the screen with the mouse, without taking focus.
    func show(openSettings: @escaping @MainActor () -> Void) {
        let panel = self.panel ?? NoticePanel()
        self.panel = panel
        let host = FirstClickHostingView(rootView: ClipboardNoticeView(
            onOpenSettings: { [weak self] in
                self?.hide()
                openSettings()
            },
            onClose: { [weak self] in self?.hide() }))
        panel.contentView = host
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 72,
                                  width: size.width, height: size.height), display: false)
        }
        panel.orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "\(Self.message) \(Self.explanation)",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.duration)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
    }
}

/// A floating panel that can never become key or main, so showing it moves no focus.
private final class NoticePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 80),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the button work on the first click in a window that is never key.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The notice is never key (⌘V must reach the user's app), so it can't take Esc or ⌘W: it has
/// a visible close button and hides by itself.
struct ClipboardNoticeView: View {
    let onOpenSettings: () -> Void
    var onClose: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.clipboard")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ClipboardNotice.message).font(.headline)
                Text(ClipboardNotice.explanation).font(.callout).foregroundStyle(.secondary)
            }
            Button(ClipboardNotice.actionTitle, action: onOpenSettings)
                .controlSize(.regular)
            PanelCloseButton(action: onClose)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 12)
        .fixedSize()
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .accessibilityElement(children: .contain)
    }
}
