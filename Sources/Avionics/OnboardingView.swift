import AvionicsCore
import SwiftUI

/// First-run walkthrough. Every step can be skipped; each feature degrades as its spec says.
struct OnboardingView: View {
    let env: ShellEnvironment
    @Bindable var nav: OnboardingNav
    let permissions: PermissionsModel
    let shortcuts: ShortcutsModel
    let loginItem: LoginItemModel
    let finish: () -> Void

    private var step: Int { nav.step.rawValue }
    private let lastStep = OnboardingStep.allCases.count - 1

    private func go(_ offset: Int) {
        nav.step = OnboardingStep(rawValue: min(max(step + offset, 0), lastStep)) ?? .welcome
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            Divider()
            HStack {
                Text("Step \(step + 1) of \(lastStep + 1)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if step > 0 { Button("Back") { go(-1) } }
                if step < lastStep {
                    Button("Skip") { go(1) }
                    Button("Continue") { go(1) }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Finish", action: finish).keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
        }
        .frame(width: 560, height: 520)
    }

    @ViewBuilder private var content: some View {
        switch nav.step {
        case .welcome: welcome
        case .accessibility: accessibility
        case .screenRecording: screenRecording
        case .apiKey: apiKey
        case .shortcuts: shortcutList
        case .hud: cockpit
        case .launchAtLogin: launchAtLogin
        }
    }

    private func heading(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.title2.weight(.semibold))
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Welcome to Avionics", symbol: "command.square")
            Text("Avionics adds four things to your Mac: a command bar, Claude, keyboard window snapping with a window switcher, and clipboard history.")
            Text("It lives in the menu bar, changes no macOS setting, and replaces nothing built in. ⌘Tab, ⌘Space, Mission Control and macOS window tiling keep working as they do now. Every feature has its own switch in Settings, and quitting Avionics releases all its shortcuts.")
                .foregroundStyle(.secondary)
        }
    }

    private var accessibility: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Accessibility", symbol: "accessibility")
            Text("Window snapping, the window switcher, pasting from clipboard history and Claude, and reading selected text all need Accessibility access. Without it those actions do nothing; everything else still works.")
            PermissionRow(title: "Accessibility",
                          detail: "Turn Avionics on in System Settings > Privacy & Security > Accessibility. This page updates by itself.",
                          granted: permissions.accessibility,
                          grant: { permissions.request(.accessibility) },
                          openSettings: { permissions.openSettings(.accessibility) })
        }
    }

    private var screenRecording: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Screen Recording", symbol: "rectangle.dashed.badge.record")
            Text("Optional. Only needed if you want to send a screenshot along with a message to Claude. Avionics never captures the screen by itself.")
            PermissionRow(title: "Screen Recording",
                          detail: "macOS may ask you to reopen Avionics after you allow it.",
                          granted: permissions.screenRecording,
                          optional: true,
                          grant: { permissions.request(.screenRecording) },
                          openSettings: { permissions.openSettings(.screenRecording) })
        }
    }

    private var apiKey: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Claude API key", symbol: "key")
            Text("Optional. Paste an Anthropic API key to use Claude chat and selection actions. It is saved in your login Keychain and nowhere else. You can add it later in Settings.")
            APIKeyField(secrets: env.context.secrets)
        }
    }

    private var shortcutList: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Your shortcuts", symbol: "keyboard")
            if shortcuts.conflictCount > 0 {
                Label("\(shortcuts.conflictCount) shortcut\(shortcuts.conflictCount == 1 ? "" : "s") clash with something on this Mac and are switched off. Change them in Settings > Shortcuts.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else {
                Text("No clashes found on this Mac. You can change any of them in Settings > Shortcuts.")
                    .foregroundStyle(.secondary)
            }
            ForEach(shortcuts.rows) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.descriptor.title)
                    Spacer()
                    Text(row.state.combo?.displayString ?? "Not set")
                        .monospaced()
                        .foregroundStyle(row.state.isConflict ? Color.red : Color.primary)
                }
                if case .conflict(_, let conflict) = row.state {
                    Text(conflict.message).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    /// Step 6, "Your cockpit" (v2 spec 11.2). The Island demo, readout and sensor switches arrive
    /// with those features; until then this step only explains them.
    private var cockpit: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Your cockpit", symbol: "gauge.with.dots.needle.67percent")
            Text("Avionics can show your Mac's instruments: an Island around the notch, readouts in the menu bar and a telemetry dashboard. Each has its own switch in Settings.")
            Text("Some readings come from undocumented sensors. Avionics only reads them; an update to macOS can break individual readings, and Avionics hides any that fail.")
                .foregroundStyle(.secondary)
        }
    }

    private var launchAtLogin: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Open at login", symbol: "power")
            Text("Off by default. Turn it on to have Avionics start when you log in. It shows in System Settings > General > Login Items, and you can remove it there too.")
            LoginItemToggle(model: loginItem)
            Text("Avionics is ready. Look for the icon in the menu bar.").foregroundStyle(.secondary)
        }
    }
}
