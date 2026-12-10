import AppKit
import QalmCore
import SwiftUI

extension LevelsCompanion.Dependencies {
    /// The real window list, screen and pill.
    @MainActor static func live(scheduler: any OneShotScheduling) -> Self {
        Self(scheduler: scheduler, clock: { ProcessInfo.processInfo.systemUptime }, windows: LevelsWindowList.read,
             screen: LevelsWindowList.menuBarScreen, presenter: LevelsPillPresenter())
    }
}

/// Read-only: the on-screen windows of the pop-up's owners, from `CGWindowListCopyWindowInfo`.
enum LevelsWindowList {
    @MainActor static func read() -> [HUDLocator.Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var bundles: [pid_t: String?] = [:]
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int ?? 0) >= HUDLocator.minimumLayer,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            if bundles[pid] == nil { bundles[pid] = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }
            guard let bundleID = bundles[pid] ?? nil, HUDLocator.bundleIDs.contains(bundleID) else { return nil }
            return HUDLocator.Window(bundleID: bundleID, layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: rect,
                                     onScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? true,
                                     alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// The display with the active menu bar (where the pop-up shows), in CoreGraphics
    /// coordinates: the screen under the pointer when menu bars are per display, else the primary.
    @MainActor static func menuBarScreen() -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        let screen = NSScreen.screensHaveSeparateSpaces
            ? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? primary
            : primary
        let f = screen.frame
        return CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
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
        // The system pop-up already announces the level; VoiceOver would hear it twice.
        .accessibilityHidden(true)
    }
}

/// Settings: where the exact levels show, in Settings > Island & Menu Bar.
struct LevelsCompanionSettingsSection: View {
    let settings: any SettingsStoring
    @State private var placement: LevelsPlacement

    init(settings: any SettingsStoring) {
        self.settings = settings
        _placement = State(initialValue: settings.get(.levelsPlacement))
    }

    var body: some View {
        Section {
            Picker("Show exact levels with volume/brightness keys", selection: $placement) {
                ForEach(LevelsPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: placement) { _, value in settings.set(.levelsPlacement, value) }
        } header: {
            Text("Exact levels")
        } footer: {
            Text("The Island always shows the level in its wings. This can add nits and dB in a small pill under the system pop-up. qalm never intercepts the keys or changes your volume or brightness.")
        }
    }
}
