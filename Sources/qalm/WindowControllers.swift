import AppKit
import QalmCore
import SwiftUI

/// Owns one titled window hosting a SwiftUI tree. The tree and its models are released when the
/// window closes, so nothing (permission polling included) runs while it is hidden.
@MainActor class HostedWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?

    var isOpen: Bool { window != nil }

    /// - Parameter sidebar: a sidebar window (Settings): the content runs under a unified
    ///   toolbar so the sidebar reaches the top edge, as in System Settings.
    func present(title: String, content: NSView, size: NSSize, sidebar: Bool = false) {
        if let window {
            bringForward(window)
            return
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if sidebar { style.insert(.fullSizeContentView) }
        let window = EscapeClosableWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: style, backing: .buffered, defer: false)
        window.title = title
        if sidebar {
            window.toolbar = NSToolbar(identifier: "settings")
            window.toolbarStyle = .unified
        }
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.delegate = self
        window.center()
        self.window = window
        bringForward(window)
    }

    private func bringForward(_ window: NSWindow) {
        FocusReturn.shared.recordBeforeOpening()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow ?? window
        // Only windows that would keep the keyboard in qalm count, not background panels or
        // windows on another Space.
        let otherOpen = closing.map { SystemPanelFocusHost.takesFocus(among: NSApp.windows, excluding: $0) } ?? false
        FocusReturn.shared.windowClosed(otherWindowOpen: otherOpen)
        tearDown()
        window?.contentView = nil
        window?.delegate = nil
        window = nil
    }

    /// Subclasses drop their models here.
    func tearDown() {}
}

@MainActor final class SettingsController: HostedWindowController {
    private let env: ShellEnvironment
    private var nav: SettingsNav?

    init(env: ShellEnvironment) {
        self.env = env
    }

    func show(tab: SettingsTab) {
        env.center?.revalidateAll()
        if let nav {
            nav.tab = tab
            if let window { FocusReturn.shared.recordBeforeOpening(); NSApp.activate(); window.makeKeyAndOrderFront(nil) }
            return
        }
        let nav = SettingsNav()
        nav.tab = tab
        self.nav = nav
        // Feature panes are built when one is selected and again whenever its switch flips, so a
        // pane never keeps the store or engine from before the flip.
        let switches = FeatureSwitchWatcher(settings: env.context.settings)
        let root = SettingsRoot(env: env, nav: nav,
                                permissions: PermissionsModel(env.context.permissions),
                                shortcuts: ShortcutsModel(hotkeys: env.context.hotkeys, center: env.center),
                                loginItem: LoginItemModel(),
                                switches: switches,
                                paneHost: FeaturePaneHost(watcher: switches) { [env] id in
                                    SettingsRoot.featureView(id, env: env)
                                },
                                paneFeatures: Set(env.features.compactMap { feature in
                                    feature.hasSettingsView ? type(of: feature).id : nil
                                }))
        present(title: "qalm Settings", content: NSHostingView(rootView: root),
                size: NSSize(width: SettingsRoot.size.width, height: SettingsRoot.size.height), sidebar: true)
    }

    override func tearDown() { nav = nil }
}

@MainActor final class OnboardingController: HostedWindowController {
    private let env: ShellEnvironment
    private var nav: OnboardingNav?

    init(env: ShellEnvironment) {
        self.env = env
    }

    func show(step: OnboardingStep) {
        if let nav, let window {
            nav.step = step
            FocusReturn.shared.recordBeforeOpening()
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let nav = OnboardingNav(apiKey: APIKeyDraftModel(secrets: env.context.secrets))
        nav.step = step
        self.nav = nav
        let root = OnboardingView(env: env, nav: nav,
                                  permissions: PermissionsModel(env.context.permissions),
                                  cheatSheet: CheatSheetModel(hotkeys: env.context.hotkeys),
                                  loginItem: LoginItemModel(),
                                  finish: { [weak self] in
                                      guard let self else { return }
                                      OnboardingProgress.finish(self.env.context.settings)
                                      self.close()
                                  },
                                  later: { [weak self] in self?.close() })
        env.center?.revalidateAll()
        present(title: "Welcome to qalm", content: NSHostingView(rootView: root), size: NSSize(width: 560, height: 520))
    }

    override func tearDown() {
        // A key typed on the API key step is kept even when the window is closed from there.
        nav?.apiKey.commit()
        nav?.apiKey.cancelChecks()
        nav = nil
        // Closing by any route (Finish, Skip, the close button) counts as done.
        env.context.settings.set(.onboardingCompleted, true)
    }
}
