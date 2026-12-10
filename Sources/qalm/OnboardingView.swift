import QalmCore
import QalmScale
import SwiftUI

/// First-run walkthrough. "Set up later" closes it and remembers the step; each feature degrades as its spec says.
struct OnboardingView: View {
    let env: ShellEnvironment
    @Bindable var nav: OnboardingNav
    let permissions: PermissionsModel
    let cheatSheet: CheatSheetModel
    let loginItem: LoginItemModel
    let finish: () -> Void
    let later: () -> Void
    @State private var warnedAboutDraft = false

    private var step: Int { nav.step.rawValue }
    private let lastStep = OnboardingStep.allCases.count - 1
    private var position: (number: Int, total: Int) { nav.step.position(accessibilityGranted: permissions.accessibility) }

    private func go(_ offset: Int) {
        nav.step = nav.step.moved(by: offset, accessibilityGranted: permissions.accessibility)
    }

    /// Set up later: a typed key that cannot be saved is said out loud once before the guide closes.
    private func setUpLater() {
        if nav.step == .apiKey, nav.apiKey.hasUnsavedDraft, !nav.apiKey.commit(), !warnedAboutDraft {
            warnedAboutDraft = true
            return
        }
        later()
    }

    /// Continue: a key typed on the API key step is saved first, and the step does not change while it cannot be.
    private func goForward() {
        if nav.step == .apiKey, !nav.apiKey.commit() { return }
        go(1)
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
                Text("Step \(position.number) of \(position.total)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if step > 0 { Button("Back") { go(-1) } }
                if step < lastStep {
                    Button("Set up later", action: setUpLater)
                    Button("Continue", action: goForward).keyboardShortcut(.defaultAction)
                } else {
                    Button("Finish", action: finish).keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
        }
        .frame(width: 560, height: 520)
        .onChange(of: nav.step) { _, new in OnboardingProgress.record(new, in: env.context.settings) }
    }

    @ViewBuilder private var content: some View {
        switch nav.step {
        case .welcome: welcome
        case .accessibility: accessibility
        case .screenRecording: screenRecording
        case .apiKey: apiKey
        case .shortcuts: shortcutList
        case .hud: instruments
        case .launchAtLogin: launchAtLogin
        }
    }

    private func heading(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.title2.weight(.semibold))
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Welcome to qalm", symbol: "command.square")
            Text(OnboardingText.welcomeIntro)
            SettingToggle(title: "Clipboard history",
                          detail: "On by default: qalm keeps what you copy on this Mac so you can find it again. Passwords and keys are never recorded. Switch it off here or any time in Settings.",
                          key: .featureEnabled(.clipboard), settings: env.context.settings)
            Text("It lives in the menu bar, changes no macOS setting, and replaces nothing built in. ⌘Tab, ⌘Space, Mission Control and macOS window tiling keep working as they do now. Every feature has its own switch in Settings, and quitting qalm releases all its shortcuts.")
                .foregroundStyle(.secondary)
        }
    }

    private var accessibility: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Accessibility", symbol: "accessibility")
            Text("Window snapping, the window switcher, pasting from clipboard history and Claude, and reading selected text all need Accessibility access. The Island also uses it to stay clear of the menus beside the notch. Without it those actions do nothing; everything else still works.")
            PermissionRow(title: "Accessibility",
                          detail: "Turn qalm on in System Settings > Privacy & Security > Accessibility. This page updates by itself.",
                          granted: permissions.accessibility,
                          grant: { permissions.request(.accessibility) })
        }
    }

    private var screenRecording: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Screen Recording", symbol: "rectangle.dashed.badge.record")
            Text("Optional. qalm uses it to send a screenshot to Claude, to show previews of your windows, and to read text from the screen. qalm never captures the screen by itself.")
            PermissionRow(title: "Screen Recording",
                          detail: "macOS applies it after qalm restarts.",
                          granted: permissions.screenRecording,
                          optional: true,
                          needsRelaunch: permissions.screenRecordingAsked,
                          grant: { permissions.request(.screenRecording) },
                          relaunch: { permissions.quitAndReopen() })
        }
    }

    private var apiKey: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Claude API key", symbol: "key")
            Text("Optional. Paste an Anthropic API key to use Claude chat and selection actions. It is saved in your Mac's Keychain and nowhere else. You can add it later in Settings.")
            APIKeyField(model: nav.apiKey, cancelCheckOnDisappear: false)
            if warnedAboutDraft, nav.apiKey.hasUnsavedDraft {
                Text("That key was not saved. Press Set up later again to leave without it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Step 5 (v2 spec 11.2): the cheat sheet.
    private var shortcutList: some View {
        let conflicts = cheatSheet.sheet.conflictCount
        return VStack(alignment: .leading, spacing: 10) {
            heading("Your shortcuts", symbol: "keyboard")
            if conflicts > 0 {
                Label("\(conflicts) shortcut\(conflicts == 1 ? "" : "s") clash with something on this Mac and \(conflicts == 1 ? "is" : "are") switched off. Change \(conflicts == 1 ? "it" : "them") in Settings > Shortcuts.",
                      systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
            } else {
                Text("No clashes found on this Mac. You can change any of them in Settings > Shortcuts, and see this sheet again from the menu bar (Shortcuts…) or by typing “keys” in the command bar.")
                    .foregroundStyle(.secondary)
            }
            CheatSheetView(model: cheatSheet)
                .nativeCard()
        }
    }

    /// Step 6, "Your instruments" (v2 spec 11.2): the Island with a live demo, the menu bar
    /// readout, the extra-readings switch, and the scale's honest limits.
    private var instruments: some View {
        let settings = env.context.settings
        return VStack(alignment: .leading, spacing: 14) {
            heading("Your instruments", symbol: "gauge.with.dots.needle.67percent")
            Text(OnboardingText.instrumentsIntro(
                dashboardShortcut: OnboardingText.shortcut("telemetry.dashboard", in: env.context.hotkeys),
                scaleShortcut: OnboardingText.shortcut("scale.toggle", in: env.context.hotkeys)))
            VStack(alignment: .leading, spacing: 6) {
                SettingToggle(title: "Island",
                              detail: "Timers, now playing, Claude and other activities around the notch. It never takes a click meant for the menu bar.",
                              key: .featureEnabled(.island), settings: settings,
                              onChange: { on in if on { postIslandDemo() } })
                Button("Show a demo", action: postIslandDemo)
                    .controlSize(.small)
            }
            SettingToggle(title: "Menu bar readout",
                          detail: "A few values beside the qalm icon, such as power and temperature.",
                          key: .islandReadoutEnabled, settings: settings)
            SettingToggle(title: "Extra readings (temperature, fans)",
                          detail: "Some readings, such as temperatures, fan speeds and trackpad force, come from places macOS does not document. qalm only reads them and never changes anything. An update to macOS can break an individual reading; qalm then hides it and everything else keeps working. Off: qalm uses documented sources only, and the scale shows relative pressure instead of grams.",
                          key: .sensorsUndocumented, settings: settings)
            VStack(alignment: .leading, spacing: 4) {
                Text("The trackpad scale: \(ScaleLimits.title.lowercased())").font(.headline)
                ForEach(ScaleLimits.points, id: \.self) { point in
                    Text("• " + point).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Posts a short demo activity, if the Island is listening (it ignores posts while it is off).
    private func postIslandDemo() {
        guard let center = env.context.activities as? ActivityCenter, center.observerCount > 0 else { return }
        center.post(Activity(id: "shell.onboarding.demo", kind: .notice, lifetime: .transient(seconds: 6),
                             glyph: ActivityGlyph(symbol: "hand.wave", tint: .accent),
                             readout: .text("hello"),
                             title: "This is the Island",
                             subtitle: "Activities from qalm surface here for a moment, then sink away."))
    }

    private var launchAtLogin: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Open at login", symbol: "power")
            Text("Off by default. Turn it on to have qalm start when you log in. It shows in System Settings > General > Login Items, and you can remove it there too.")
            LoginItemToggle(model: loginItem)
            Text("qalm is ready. Look for the icon in the menu bar.").foregroundStyle(.secondary)
        }
    }
}
