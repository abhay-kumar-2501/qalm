import AppKit
import QalmCore
import QalmIsland
import QalmTime
import SwiftUI

/// The one Settings window: Island, Events and General, as tabs. Closes with its ✕ button, Esc
/// (`EscapeClosableWindow`) and ⌘W (the main menu). There is no reset or remove-all-data here:
/// the settings folder also holds the full app's data, which must survive.
@MainActor final class IslandSettingsWindowController: NSObject, NSWindowDelegate {
    private let context: AppContext
    private let island: IslandFeature
    private(set) var window: NSWindow?

    init(context: AppContext, island: IslandFeature) {
        self.context = context
        self.island = island
    }

    func show() {
        if let window {
            bringForward(window)
            return
        }
        let root = IslandSettingsRoot(context: context, island: island.makeSettingsView(),
                                      loginItem: LoginItemModel())
        let window = EscapeClosableWindow(contentRect: NSRect(origin: .zero, size: IslandSettingsRoot.size),
                                          styleMask: [.titled, .closable, .miniaturizable],
                                          backing: .buffered, defer: false)
        window.title = "qalm Settings"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)
        window.delegate = self
        window.center()
        self.window = window
        bringForward(window)
    }

    func close() { window?.close() }

    private func bringForward(_ window: NSWindow) {
        FocusReturn.shared.recordBeforeOpening()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow ?? window
        let otherOpen = closing.map { SystemPanelFocusHost.takesFocus(among: NSApp.windows, excluding: $0) } ?? false
        FocusReturn.shared.windowClosed(otherWindowOpen: otherOpen)
        // Drop the views (and the models they hold) so nothing keeps observing settings.
        window?.contentView = nil
        window?.delegate = nil
        window = nil
    }
}

/// Island (the same pane as the full app, configured `.islandOnly`), Events (the calendar
/// switch from Time) and General.
struct IslandSettingsRoot: View {
    static let size = NSSize(width: 560, height: 620)

    let context: AppContext
    let island: AnyView?
    let loginItem: LoginItemModel

    var body: some View {
        TabView {
            Tab("Island", systemImage: "capsule") {
                island
            }
            Tab("Events", systemImage: "calendar") {
                Form { TimeFeature.calendarSettingsSection(context: context) }
                    .formStyle(.grouped)
            }
            Tab("General", systemImage: "gearshape") {
                IslandGeneralPane(directory: context.settingsDirectory, loginItem: loginItem)
            }
        }
        .frame(minWidth: Self.size.width, minHeight: Self.size.height)
    }
}

/// Open at login, the version, the data folder and Quit. No reset or remove-all-data.
struct IslandGeneralPane: View {
    let directory: URL
    let loginItem: LoginItemModel

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                LoginItemToggle(model: loginItem)
            }
            Section {
                LabeledContent("qalm", value: Self.version)
                Button("Reveal Data Folder") { Self.reveal(directory) }
            } footer: {
                Text("Settings live in the data folder, shared with the full qalm app.")
            }
            Section {
                Button("Quit qalm") { NSApp.terminate(nil) }
            }
        }
        .formStyle(.grouped)
    }

    private static func reveal(_ folder: URL) {
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else {
            NSWorkspace.shared.open(folder.deletingLastPathComponent())
        }
    }
}
