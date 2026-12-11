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

/// An Island-styled panel under the notch: a title, a sentence of why, "Not Now" and "Allow Access…".
/// A close button, Esc and Command-W all mean "Not Now". qalm never presses either button. The
/// panel is as tall as its content needs (so the sentence fits at any text size) and centered on
/// the notch, so it stays symmetric under it.
@MainActor final class LiveIslandAccessibilityPrompt: IslandAccessibilityPrompting {
    private var panel: PromptPanel?

    func present(on geometry: IslandGeometry, allow: @escaping @MainActor () -> Void,
                 notNow: @escaping @MainActor () -> Void) {
        dismiss()
        let view = IslandAccessibilityPromptView(
            allow: { [weak self] in self?.dismiss(); allow() },
            notNow: { [weak self] in self?.dismiss(); notNow() })
        let host = NSHostingView(rootView: view)
        let size = IslandAccessibilityPromptView.panelSize(of: host)
        host.frame = CGRect(origin: .zero, size: size)
        let frame = IslandAccessibilityPromptView.panelFrame(on: geometry, size: size)
        let panel = PromptPanel(frame: frame)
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

    /// The panel's width; its height is whatever the content needs (`panelSize(of:)`).
    static let width: CGFloat = 320
    /// Never shorter than this, so the panel keeps its proportions with a short body.
    static let minimumHeight: CGFloat = 136

    /// The size for a hosting view of this prompt: the fixed width and the height the content
    /// needs at the current text size, with the minimum as a floor.
    @MainActor static func panelSize(of host: NSHostingView<IslandAccessibilityPromptView>) -> CGSize {
        let fit = host.fittingSize
        return CGSize(width: width, height: max(minimumHeight, fit.height.rounded(.up)))
    }

    /// Where the panel sits: centered on the notch (the display's middle without one), just under it.
    static func panelFrame(on geometry: IslandGeometry, size: CGSize) -> CGRect {
        let centerX = geometry.notch?.midX ?? geometry.frame.midX
        let top = geometry.frame.maxY - (geometry.notch?.height ?? 24) - 10
        return CGRect(x: centerX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Text(IslandAccessibility.promptTitle)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(action: notNow) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityLabel("Close")
            }
            Text(IslandAccessibility.promptBody)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(IslandAccessibility.promptNotNow, action: notNow).keyboardShortcut(.cancelAction)
                Button(IslandAccessibility.promptAllow, action: allow).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Self.width, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.black)
            // Command-W closes it like every qalm window. In the background so it adds no spacing.
            Button("", action: notNow).keyboardShortcut("w").frame(width: 0, height: 0).opacity(0)
        }
    }
}
