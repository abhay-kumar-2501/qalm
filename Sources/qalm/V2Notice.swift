import AppKit
import QalmCore
import SwiftUI

/// The one-time "what changed" notice for users coming from v1 (spec 2.8 step 5): the cheat sheet
/// with a "was" column, the actions that lost their key, and **Keep my v1 shortcuts**.
@MainActor final class V2NoticeController: HostedWindowController {
    private let env: ShellEnvironment

    init(env: ShellEnvironment) {
        self.env = env
    }

    /// True for a v1 install that has not seen the notice: the migration ran on this launch, or
    /// on an earlier one (its `hotkeys.bindings.v1` backup is written only for v1 installs).
    static func isDue(settings: any SettingsStoring, migratedNow: Bool) -> Bool {
        guard !settings.get(.v2NoticeShown) else { return false }
        return migratedNow || settings.get(.hotkeyBindingsV1Backup) != nil
    }

    func show() {
        guard !isOpen else { return }
        env.context.settings.set(.v2NoticeShown, true)
        let height = V2NoticeView.height(visibleHeight: (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.height)
        let root = V2NoticeView(model: CheatSheetModel(hotkeys: env.context.hotkeys, showsChanges: true),
                                keepV1: { [weak self] in self?.keepV1() },
                                done: { [weak self] in self?.close() },
                                height: height)
        present(title: "What changed in qalm v2", content: NSHostingView(rootView: root),
                size: NSSize(width: V2NoticeView.size.width, height: height))
    }

    private func keepV1() {
        env.center?.applyPreset(.v1Legacy)
        close()
    }
}

struct V2NoticeView: View {
    static let size = CGSize(width: 640, height: 600)

    /// The window height: 600 pt, or what a short display has room for, so the buttons at the
    /// bottom stay on screen (the list above them scrolls).
    static func height(visibleHeight: CGFloat?) -> CGFloat {
        guard let visibleHeight else { return size.height }
        return min(size.height, max(320, visibleHeight - 40))
    }

    let model: CheatSheetModel
    let keepV1: () -> Void
    let done: () -> Void
    var height: CGFloat = Self.size.height

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                        Text("One rule for every shortcut")
                            .font(.largeTitle)
                    }
                    Text("qalm's shortcuts now share one prefix: hold ⌃⌥ and press one key. Keys you set yourself are kept. Where a key moved, its row says what it was; actions that lost their key are listed at the end and are still in the command bar.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    CheatSheetView(model: model, columns: 1)
                }
                .padding(24)
            }
            Divider()
            HStack(alignment: .center, spacing: 12) {
                Text("Keep my v1 shortcuts puts every v1 key back. ⌃⌥D then snaps a window to the left third of the screen, so the Mac Stats dashboard has no shortcut; open it from the menu bar or the command bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Keep my v1 shortcuts", action: keepV1).buttonStyle(.bordered)
                Button("Use the new shortcuts", action: done)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: Self.size.width, height: height)
        // Esc closes the notice, like Use the new shortcuts (the v1 keys are kept only by the button).
        .background {
            Button("Close", action: done)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}
