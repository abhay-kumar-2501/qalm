import AppKit
import SwiftUI

/// The first-time Accessibility ask, behind a seam so tests never open a window or a system prompt.
@MainActor protocol IslandAccessibilityPrompting: AnyObject {
    /// Shows the small prompt under the notch of `geometry`'s display. `allow` and `notNow` each
    /// run once; the prompt is gone after either (and after `dismiss`).
    func present(on geometry: IslandGeometry, allow: @escaping @MainActor () -> Void,
                 notNow: @escaping @MainActor () -> Void)
    func dismiss()
}

/// No prompt (the default: only the app wires the live one).
@MainActor final class IslandNoAccessibilityPrompt: IslandAccessibilityPrompting {
    func present(on geometry: IslandGeometry, allow: @escaping @MainActor () -> Void,
                 notNow: @escaping @MainActor () -> Void) {}
    func dismiss() {}
}

/// An Island-styled panel under the notch: one line, "Allow" and "Not now". A close button, Esc
/// and Command-W all mean "Not now". qalm never presses either button.
@MainActor final class LiveIslandAccessibilityPrompt: IslandAccessibilityPrompting {
    private var panel: PromptPanel?

    func present(on geometry: IslandGeometry, allow: @escaping @MainActor () -> Void,
                 notNow: @escaping @MainActor () -> Void) {
        dismiss()
        let size = CGSize(width: 300, height: 104)
        let centerX = geometry.notch?.midX ?? geometry.frame.midX
        let top = geometry.frame.maxY - (geometry.notch?.height ?? 24) - 10
        let frame = CGRect(x: centerX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        let panel = PromptPanel(frame: frame)
        let view = IslandAccessibilityPromptView(
            allow: { [weak self] in self?.dismiss(); allow() },
            notNow: { [weak self] in self?.dismiss(); notNow() })
        let host = NSHostingView(rootView: view)
        // Key only once the pointer is on it (so Esc and Command-W reach it), never at show:
        // nothing the person is typing into loses focus.
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: panel, userInfo: nil))
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private final class PromptPanel: NSPanel {
        init(frame: CGRect) {
            super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            hidesOnDeactivate = false
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true
            isReleasedWhenClosed = false
            animationBehavior = .none
            appearance = NSAppearance(named: .darkAqua)
        }

        override var canBecomeKey: Bool { true }

        override func mouseEntered(with event: NSEvent) { makeKey() }
    }
}

struct IslandAccessibilityPromptView: View {
    let allow: () -> Void
    let notNow: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top) {
                Text(IslandAccessibility.promptLine)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(action: notNow) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityLabel("Close")
            }
            HStack(spacing: 8) {
                Button("Not now", action: notNow).keyboardShortcut(.cancelAction)
                Button("Allow", action: allow).keyboardShortcut(.defaultAction)
            }
            // Command-W closes it like every qalm window.
            Button("", action: notNow).keyboardShortcut("w").frame(width: 0, height: 0).opacity(0)
        }
        .padding(16)
        .frame(width: 300)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.black))
    }
}
