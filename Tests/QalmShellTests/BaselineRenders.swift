import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import qalm

/// P0 baseline renders of today's shell surfaces: the menu bar status item, Settings, onboarding,
/// the cheat sheet and the what's-new notice. The status item's `NSMenu` is drawn by the system
/// and cannot be captured offscreen, so the menu baseline is the status item itself (the real
/// glyph from `AppDelegate.statusItemImage()`, with and without the conflict dot) in a strip of
/// menu bar. Runs only under `scripts/render.sh --baseline`.
@MainActor @Suite(.enabled(if: Render.baselineEnabled), .serialized)
struct BaselineRenders {
    struct MenuBarStrip: View {
        let conflict: Bool
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            HStack(spacing: 16) {
                Image(systemName: "apple.logo").font(.system(size: 14, weight: .semibold))
                Text("Finder").fontWeight(.bold)
                Text("File")
                Spacer()
                Image(nsImage: AppDelegate.statusItemImage())
                    .renderingMode(.template)
                    .overlay(alignment: .topTrailing) {
                        if conflict { Circle().fill(Color(nsColor: .systemOrange)).frame(width: 4, height: 4).offset(x: 1, y: -1) }
                    }
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("Tue 1 Dec 14:06")
            }
            .font(.system(size: 13))
            .foregroundStyle(scheme == .dark ? .white : .black)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(scheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.55))
        }
    }

    @Test func menuBarStatusItem() throws {
        let size = CGSize(width: 480, height: 24)
        try Render.baseline(MenuBarStrip(conflict: false), id: .menu, state: "status-item", size: size, frame: .bare,
                            margin: 8, minColours: 8)
        try Render.baseline(MenuBarStrip(conflict: true), id: .menu, state: "status-item-conflict", size: size,
                            frame: .bare, margin: 8, minColours: 8)
    }

    /// The detail pane of each tab. The window's `NavigationSplitView` sidebar draws a
    /// behind-window material that renders black offscreen, so the sidebar is left out.
    @Test func settings() throws {
        let permissions = FakePermissions()
        permissions.statuses[.screenRecording] = .notDetermined
        let env = makeShellEnvironment(permissions: permissions)
        let size = CGSize(width: SettingsRoot.size.width - 200, height: SettingsRoot.size.height)
        let frame = RenderFrame.window(cornerRadius: 10)
        try Render.baseline(GeneralPane(env: env, permissions: PermissionsModel(permissions), loginItem: LoginItemModel()),
                            id: .settings, state: "general", size: size, frame: frame, maxBytes: 600_000)
        try Render.baseline(ShortcutsPane(env: env, model: ShortcutsModel(hotkeys: env.context.hotkeys, center: nil)),
                            id: .settings, state: "shortcuts", size: size, frame: frame, maxBytes: 600_000)
        try Render.baseline(AboutPane(dataDirectory: env.context.settingsDirectory),
                            id: .settings, state: "about", size: size, frame: frame, maxBytes: 600_000)
    }

    @Test func onboarding() throws {
        let env = makeShellEnvironment()
        for (step, state) in [(OnboardingStep.welcome, "welcome"), (.shortcuts, "shortcuts")] {
            let nav = OnboardingNav()
            nav.step = step
            let view = OnboardingView(env: env, nav: nav, permissions: PermissionsModel(env.context.permissions),
                                      cheatSheet: CheatSheetModel(hotkeys: env.context.hotkeys),
                                      loginItem: LoginItemModel(), finish: {})
            try Render.baseline(view, id: .onboarding, state: state, size: CGSize(width: 560, height: 520),
                                frame: .window(cornerRadius: 10), maxBytes: 600_000)
        }
    }

    @Test func cheatSheet() throws {
        let env = makeShellEnvironment()
        let view = CheatSheetPanelView(model: CheatSheetModel(hotkeys: env.context.hotkeys), close: {})
        try Render.baseline(view, id: .cheat, state: "main",
                            size: CGSize(width: CheatSheetController.size.width, height: CheatSheetController.size.height),
                            maxBytes: 600_000)
    }

    @Test func whatsNew() throws {
        let env = makeShellEnvironment()
        let view = V2NoticeView(model: CheatSheetModel(hotkeys: env.context.hotkeys, showsChanges: true),
                                keepV1: {}, done: {})
        try Render.baseline(view, id: .whatsNew, state: "notice", size: V2NoticeView.size,
                            frame: .window(cornerRadius: 10), maxBytes: 600_000)
    }
}
