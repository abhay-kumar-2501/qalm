import AppKit
import QalmCore
import SwiftUI

extension LevelsCompanion.Dependencies {
    /// The real window list, screen and pill.
    @MainActor static func live(scheduler: any OneShotScheduling) -> Self {
        Self(scheduler: scheduler, windows: LevelsWindowList.read, screen: { CGDisplayBounds(CGMainDisplayID()) },
             presenter: LevelsPillPresenter())
    }
}

/// Read-only: the on-screen windows of the pop-up's owners, from `CGWindowListCopyWindowInfo`.
enum LevelsWindowList {
    @MainActor static func read() -> [HUDLocator.Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { info in
            guard let owner = info[kCGWindowOwnerName as String] as? String, HUDLocator.owners.contains(owner),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return HUDLocator.Window(owner: owner, layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: rect,
                                     onScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? true,
                                     alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }
}

/// The pill: a transient, non-interactive overlay (never key, never main, ignores the mouse,
/// on every Space). Not a window the user manages, so it has no close button.
private final class LevelsPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor @Observable final class LevelsPillModel {
    var readout = LevelsReadout(kind: .volume, text: "", detail: nil, level: nil, symbol: "speaker.fill")
}

@MainActor final class LevelsPillPresenter: LevelsPresenting {
    private var panel: LevelsPanel?
    private let model = LevelsPillModel()
    private var hiding = false

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func show(_ readout: LevelsReadout, frame: CGRect, entrance: Bool) {
        let panel = self.panel ?? makePanel()
        let mainHeight = NSScreen.screens.first?.frame.height ?? frame.maxY
        let target = HUDLocator.appKitFrame(frame, mainScreenHeight: mainHeight)
        if entrance || !panel.isVisible || hiding {
            model.readout = readout
            hiding = false
            panel.setFrame(target, display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 1
            }
        } else {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0)) {
                model.readout = readout
            }
            if panel.frame != target { panel.setFrame(target, display: true) }
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        hiding = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hiding else { return }
                self.hiding = false
                panel.orderOut(nil)
            }
        })
    }

    private func makePanel() -> LevelsPanel {
        let panel = LevelsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = NSHostingView(rootView: LevelsPillView(model: model))
        self.panel = panel
        return panel
    }
}

/// One line: symbol, value text (numbers roll), a thin level bar; glass, the HUD's radius.
struct LevelsPillView: View {
    let model: LevelsPillModel

    var body: some View {
        let readout = model.readout
        HStack(spacing: 10) {
            Image(systemName: readout.symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(readout.text)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let detail = readout.detail {
                    Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                } else if let level = readout.level {
                    GeometryReader { geo in
                        Capsule().fill(.quaternary)
                            .overlay(alignment: .leading) {
                                Capsule().fill(.primary).frame(width: geo.size.width * level)
                            }
                    }
                    .frame(height: 4)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .nativeGlass(cornerRadius: HUDLocator.pillHeight / 2)
        .accessibilityElement(children: .combine)
    }
}

/// Settings: the switch and the placement, in Settings > Island & Menu Bar.
struct LevelsCompanionSettingsSection: View {
    let settings: any SettingsStoring
    @State private var enabled: Bool
    @State private var placement: LevelsPlacement

    init(settings: any SettingsStoring) {
        self.settings = settings
        _enabled = State(initialValue: settings.get(.levelsCompanionEnabled))
        _placement = State(initialValue: settings.get(.levelsPlacement))
    }

    var body: some View {
        Section {
            Toggle("Show exact levels with volume/brightness keys", isOn: $enabled)
                .onChange(of: enabled) { _, on in settings.set(.levelsCompanionEnabled, on) }
            if enabled {
                Picker("Show them", selection: $placement) {
                    ForEach(LevelsPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: placement) { _, value in settings.set(.levelsPlacement, value) }
            }
        } header: {
            Text("Exact levels")
        } footer: {
            Text("Nits and dB beside the system's own pop-up. qalm never intercepts the keys and never changes either.")
        }
    }
}
