import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmWindows

/// Renders the Windows surfaces' real views to PNG files for design review
/// (`QALM_COMMANDBAR_SNAPSHOTS=<dir> scripts/test.sh --filter WindowsSnapshotRenders`). Off unless
/// the variable is set; it asserts nothing about pixels. Glass does not render offscreen, so a
/// soft gradient and a translucent rounded fill stand in for it. `scripts/render.sh --baseline`
/// also runs it, writing `baseline/windows/windows-<name>-<variant>.png` through the render kit.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil
                           || Render.baselineEnabled))
struct WindowsSnapshotRenders {
    let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] ?? ".")

    static let apps = [
        "/System/Applications/TextEdit.app", "/Applications/Safari.app", "/System/Applications/Mail.app",
        "/System/Applications/Notes.app", "/System/Applications/Calendar.app",
        "/System/Applications/Utilities/Terminal.app", "/System/Applications/Music.app",
        "/System/Applications/Preview.app", "/System/Library/CoreServices/Finder.app",
    ]

    func icon(_ index: Int) -> NSImage {
        NSWorkspace.shared.icon(forFile: Self.apps[index % Self.apps.count])
    }

    /// A glass stand-in around `content`.
    func backdrop<Content: View>(_ size: CGSize, @ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            // Flat backdrop (a gradient makes every pixel unique and the PNG large).
            Color(red: 0.45, green: 0.52, blue: 0.64)
            content()
                .frame(width: size.width, height: size.height)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(red: 0.95, green: 0.95, blue: 0.96)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(width: size.width + 32, height: size.height + 32)
        .environment(\.colorScheme, .light)
    }

    /// The legacy file (when its variable is set) and the baseline render (under render.sh --baseline).
    func emit<Content: View>(_ size: CGSize, _ name: String, scale: CGFloat, window: Bool = false,
                             @ViewBuilder _ content: () -> Content) throws {
        try Render.baseline(content(), id: .windows, state: name, size: size,
                            frame: window ? .window(cornerRadius: 10) : .todayGlass(cornerRadius: 16))
        guard ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil else { return }
        try write(backdrop(size, content), name, scale: scale)
    }

    func write<V: View>(_ view: V, _ name: String, scale: CGFloat = 2) throws {
        guard ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            Issue.record("render failed: \(name)")
            return
        }
        try png.write(to: directory.appendingPathComponent("windows-\(name).png"))
    }

    /// The built-in display with three windows, Safari the target.
    var screen: MiniScreenSpec {
        let screens = Layouts.sideBySide
        let windows = [
            CGWindowEntry(pid: 1, windowNumber: 1, frame: rect(140, 120, 860, 620)),     // Safari, front
            CGWindowEntry(pid: 2, windowNumber: 2, frame: rect(760, 60, 640, 520)),      // Mail
            CGWindowEntry(pid: 3, windowNumber: 3, frame: rect(40, 300, 520, 520)),      // Notes, back
        ]
        let details = ScreenDetails(name: "Built-in Retina Display", notch: rect(0.438, 0, 0.124, 0.034))
        return MiniScreenBuilder.spec(screenAt: 0, screens: screens, details: details, windows: windows,
                                      bundlePath: { Self.apps[Int($0)] }, target: rect(140, 120, 860, 620))!
    }

    @Test func renderPicker() throws {
        let state = SnapPickerState()
        state.title = "Apple — Start page"
        state.bundlePath = Self.apps[1]
        state.displayNames = ["Built-in Retina Display", "Studio Display"]
        state.displayIndex = 0
        state.spec = screen
        state.hoveredTile = .snap(.leftHalf)
        state.hoverGhost = MiniScreenSpec.unitRect(rect(0, 37, 735, 849), in: rect(0, 0, 1470, 956))
        state.layouts = ["Desk", "Writing", "Review"]
        state.status = "860 × 620 at 140, 120"
        try emit(SnapPickerView.size, "picker", scale: 1.75) { SnapPickerView(state: state, staticLayout: true) }
    }

    func switcherRows() -> [SwitcherRow] {
        let screens = Layouts.sideBySide
        let specs: [(String, String, Bool, Bool, CGRect)] = [
            ("Apple — Start page", "Safari", true, false, rect(140, 120, 860, 620)),
            ("Inbox — 12 messages", "Mail", true, false, rect(760, 60, 640, 520)),
            ("Grocery list", "Notes", true, false, rect(40, 300, 520, 520)),
            ("README.md", "TextEdit", true, false, rect(1600, 0, 1280, 1416)),
            ("Planning", "Calendar", false, false, rect(0, 37, 1470, 849)),
            ("zsh — 120×40", "Terminal", false, true, rect(200, 200, 700, 500)),
            ("Quarterly report.pdf", "Preview", false, false, rect(735, 37, 735, 849)),
        ]
        let pids: [String: pid_t] = ["Safari": 1, "Mail": 2, "Notes": 3, "TextEdit": 0, "Calendar": 4, "Terminal": 5,
                                     "Preview": 7]
        return specs.enumerated().map { index, spec in
            let pid = pids[spec.1] ?? 0
            return SwitcherRow(id: index, pid: pid, title: spec.0, appName: spec.1, isMinimized: spec.3, isOnScreen: spec.2,
                               frame: spec.4, screenIndex: MiniScreenBuilder.screenIndex(for: spec.4, screens: screens),
                               windowNumber: UInt32(index + 1), bundlePath: Self.apps[Int(pid)])
        }
    }

    @Test func renderSwitcherList() throws {
        let model = SwitcherViewModel()
        model.session = SwitcherSession(rows: SwitcherSections.displayOrder(switcherRows()), forward: true)
        let rows = model.session!.visible
        let height = SwitcherPanelPresenter.listHeight(rows: rows.count, sections: SwitcherSections.sections(rows).count)
        let size = CGSize(width: SwitcherPanelPresenter.width, height: height)
        try emit(size, "switcher-list", scale: 1.5) {
            SwitcherView(model: model, screens: Layouts.sideBySide, displayNames: ["Built-in", "Studio Display"],
                         icon: { row in icon(Int(row.pid)) }, onClick: { _ in }, staticLayout: true)
        }
    }

    @Test func renderSwitcherGrid() throws {
        let model = SwitcherViewModel()
        model.gridAvailable = true
        model.style = .grid
        var rows = switcherRows()
        rows.append(SwitcherRow(id: 99, pid: 8, title: "Downloads", appName: "Finder", isMinimized: false, isOnScreen: false,
                                frame: rect(300, 140, 900, 560), screenIndex: 0, bundlePath: Self.apps[8]))
        model.session = SwitcherSession(rows: SwitcherSections.displayOrder(rows), forward: true)
        let count = rows.count
        let size = CGSize(width: SwitcherGridView.width(count: count),
                          height: SwitcherPanelPresenter.filterHeight + SwitcherGridView.height(count: count)
                              + NativeKitMetrics.actionBarHeight)
        try emit(size, "switcher-grid", scale: 1.25) {
            SwitcherView(model: model, screens: Layouts.sideBySide, displayNames: [],
                         icon: { row in icon(Int(row.pid)) }, onClick: { _ in }, staticLayout: true)
        }
    }

    @Test func renderSettingsLayouts() throws {
        let store = WindowLayoutStore(directory: temporaryDirectory())
        func window(_ app: String, _ x: Double, _ w: Double) -> LayoutWindow {
            LayoutWindow(bundleID: app, order: 0, display: .builtIn, frame: LayoutFrame(x: x, y: 0, width: w, height: 1))
        }
        store.save(WindowLayout(name: "Desk", signature: "s", windows: [window("a", 0, 0.5), window("b", 0.5, 0.5)], savedAt: nil))
        store.save(WindowLayout(name: "Writing", signature: "s",
                                windows: [window("a", 0, 0.667), window("c", 0.667, 0.333)], savedAt: nil))
        store.save(WindowLayout(name: "Review", signature: "s", windows: [
            LayoutWindow(bundleID: "a", order: 0, display: .builtIn, frame: LayoutFrame(x: 0, y: 0, width: 0.5, height: 0.5)),
            LayoutWindow(bundleID: "b", order: 0, display: .builtIn, frame: LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 0.5)),
            LayoutWindow(bundleID: "c", order: 0, display: .builtIn, frame: LayoutFrame(x: 0, y: 0.5, width: 1, height: 0.5)),
        ], savedAt: nil))
        // `Form` does not render offscreen: the "Saved layouts" section's rows in a grouped card.
        let view = backdrop(CGSize(width: 520, height: 300)) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Saved layouts").font(.headline)
                VStack(spacing: 0) {
                    ForEach(Array(store.layouts.enumerated()), id: \.offset) { index, layout in
                        if index > 0 { Divider() }
                        HStack {
                            LayoutSummary(layout: layout, spec: MiniScreenBuilder.layoutSpecs(
                                layout, screens: Layouts.single, isRunning: { $0 != "c" }).first)
                            Spacer()
                            Image(systemName: "pencil").foregroundStyle(Color.accentColor)
                            Image(systemName: "trash").foregroundStyle(Color.accentColor).padding(.leading, 8)
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
            }
            .padding(20)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        try write(view, "settings-layouts", scale: 1.5)
    }
}
