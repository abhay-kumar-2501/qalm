import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmControl

/// Renders the real control panel view to PNG files for design review
/// (`QALM_COMMANDBAR_SNAPSHOTS=<dir> scripts/test.sh --filter ControlSnapshotRenders`). Off unless
/// the variable is set; it asserts nothing about pixels. The native Slider, Toggle and Picker are
/// AppKit-backed, which `ImageRenderer` cannot draw, so the view is drawn through an offscreen
/// `NSHostingView` (`cacheDisplay`), over a backdrop imitating the panel glass.
/// `scripts/render.sh --baseline` also runs it, writing `baseline/control/control-<state>-<variant>.png`
/// through the render kit.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil
                           || Render.baselineEnabled))
struct ControlSnapshotRenders {
    /// 62% volume, three outputs, keep awake on with a countdown, two displays dimming.
    func fakeState() -> (ControlHarness, ControlPanelModel) {
        let h = ControlHarness()
        h.audio.deviceList.append(AudioDevice(id: 5, name: "LG UltraFine", uid: "lg", hasOutput: true, hasInput: false))
        h.audio.state[FakeAudio.key(5, .output)] = FakeAudio.State(volume: 0.4, muted: false)
        h.audio.state[FakeAudio.key(1, .output)]?.volume = 0.62
        h.audio.defaults[.input] = 2
        h.hub.publish("audio.output.transport", .text("Built-in"))
        h.clock.now = Date()                          // the countdown is drawn against the wall clock
        h.feature.start()
        h.feature.keepAwake.start(display: false, until: h.clock.now.addingTimeInterval(58 * 60 + 12))
        _ = h.feature.dimming.set(40, on: h.gamma.displayList[0])
        _ = h.feature.dimming.set(20, on: h.gamma.displayList[1])
        return (h, h.openPanel())
    }

    @Test func renderControlPanel() throws {
        let dir = ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

        let (h, model) = fakeState()
        if let dir { try write(model, to: dir.appendingPathComponent("control-panel.png")) }
        try baseline(model, state: "main")

        h.audio.state[FakeAudio.key(1, .output)]?.volumeSettable = false
        model.handle(.adjust(1))                       // refused: springs back, red status
        if let dir { try write(model, to: dir.appendingPathComponent("control-panel-failure.png")) }
        try baseline(model, state: "failure")
    }

    private func baseline(_ model: ControlPanelModel, state: String) throws {
        let view = ControlPanelView(model: model)
        try Render.baseline(view, id: .control, state: state, size: Render.fittingSize(view),
                            frame: .todayGlass(cornerRadius: NativeMetrics.panelCornerRadius))
    }

    private func write(_ model: ControlPanelModel, to url: URL) throws {
        let content = ZStack {
            LinearGradient(colors: [Color(red: 0.42, green: 0.52, blue: 0.68), Color(red: 0.62, green: 0.54, blue: 0.62)],
                           startPoint: .top, endPoint: .bottom)
            ControlPanelView(model: model)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.92),
                            in: RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous))
                .padding(20)
        }
        .fixedSize()
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            Issue.record("no bitmap for \(url.lastPathComponent)")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("png failed: \(url.lastPathComponent)")
            return
        }
        try png.write(to: url)
        window.contentView = nil
    }
}
