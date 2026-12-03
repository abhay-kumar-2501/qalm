import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmIsland

/// Renders the Island's real views in each mode to PNG files, over a drawn menu bar and notch,
/// for design review (`QALM_ISLAND_SNAPSHOTS=<dir> scripts/test.sh --filter IslandSnapshotRenders`).
/// Off unless the variable is set; it asserts nothing about pixels. `scripts/render.sh --baseline`
/// also runs it, writing each mode as `baseline/island/island-<mode>-<variant>.png` through the
/// render kit (over the kit's dusk wallpaper; the Island itself is always dark).
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_ISLAND_SNAPSHOTS"] != nil
                           || Render.baselineEnabled))
struct IslandSnapshotRenders {
    let h = IslandHarness()
    let canvas = CGSize(width: 640, height: 230)

    /// A 640 pt slice of this Mac's top edge: the notch centred, menu bar 33 pt.
    var screen: IslandScreen {
        notchedScreen(width: 640, height: 230, notchMinX: (640 - 179) / 2, notchWidth: 179, safeTop: 32, band: 33)
    }

    func entry(_ activity: Activity) -> IslandPresentation {
        var arbiter = IslandArbiter()
        arbiter.post(activity, now: t0)
        return arbiter.presentation()
    }

    @Test func renderEveryMode() throws {
        let legacyDir = ProcessInfo.processInfo.environment["QALM_ISLAND_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
        if let legacyDir { try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true) }
        let volume = Activity(id: "audio.volume", kind: .audio, lifetime: .transient(seconds: 1.5),
                              glyph: ActivityGlyph(symbol: "speaker.wave.2.fill", tint: .primary), readout: .level(0.62),
                              title: "Volume", subtitle: "62%", rows: [("Device", "MacBook Air Speakers")])
        let brightness = Activity(id: "display.brightness", kind: .brightness, lifetime: .transient(seconds: 1.5),
                                  glyph: ActivityGlyph(symbol: "sun.max.fill", tint: .primary), readout: .level(0.76),
                                  title: "Brightness", subtitle: "412 nits", rows: [("Brightness", "76%")])
        let charging = Activity(id: "power.charging", kind: .power, lifetime: .ongoing,
                                glyph: ActivityGlyph(symbol: "bolt.fill", tint: .accent, progress: 0.82),
                                readout: .text("82%"), title: "Charging", subtitle: "USB-C Power Adapter")
        let plug = Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 4),
                            glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("70 W"), title: "Charger connected")
        let unplug = Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 4),
                              glyph: ActivityGlyph(symbol: "battery.25percent"), readout: .text("Battery"), title: "On battery")
        let lowPower = Activity(id: "power.lowPower", kind: .power, lifetime: .transient(seconds: 3),
                                glyph: ActivityGlyph(symbol: "leaf.fill"), readout: .text("On"), title: "Low Power Mode on")
        let cases: [(String, IslandPresentation, IslandMode, Bool)] = [
            ("closed", .idle, .closed, false),
            ("volume-peek", entry(volume), .wings(wing: 44, strip: IslandConstants.barStrip), false),
            ("brightness-peek", entry(brightness), .wings(wing: 62, strip: IslandConstants.barStrip), false),
            ("volume-under-notch", entry(volume), .below(ear: 7), false),
            ("charging-peek", entry(charging), .wings(wing: 70, strip: 0), false),
            ("held-peek", entry(plug), .wings(wing: 70, strip: 0), false),
            ("lowpower-peek", entry(lowPower), .wings(wing: 70, strip: 0), false),
            ("low-battery-peek", entry(unplug), .wings(wing: 70, strip: 0), false),
            ("volume-expanded", entry(volume), .expanded(height: 150), true),
            ("charging-expanded", entry(charging), .expanded(height: 160), true),
            ("idle-expanded", .idle, .expanded(height: 160), true),
        ]
        for (name, presentation, mode, _) in cases {
            let content = IslandContentModel()
            content.presentation = presentation
            var battery = IslandBatteryState()
            battery.percent = name.hasPrefix("low-battery") ? 14 : 82
            battery.charging = name.contains("charging")
            battery.onAC = name.contains("charging") || name.contains("held")
            battery.lowPowerMode = name.contains("lowpower")
            battery.timeRemaining = TimeInterval(battery.charging ? 2460 : 15120)
            battery.adapterWatts = 70
            battery.systemWatts = 6.8
            battery.cycles = 87
            battery.health = 100
            content.battery = battery
            content.quickActions = [
                IslandQuickAction(id: "t", title: "5 min", symbol: "timer") {},
                IslandQuickAction(id: "a", title: "Keep awake", symbol: "cup.and.saucer") {},
                IslandQuickAction(id: "s", title: "Settings", symbol: "slider.horizontal.3") {},
            ]
            var mode = mode
            if case .wings = mode, let face = content.collapsedFace {
                // The width the controller would plan with room on both sides.
                mode = IslandPlanner.collapsedMode(IslandText.wingContent(face), leftSpan: 300, rightSpan: 300)
            }
            let display = IslandDisplayModel(content: content, screen: screen)
            display.mode = mode
            let stage = IslandStage(mode: mode, shape: display.geometry.shape(for: mode), shown: true)
            let stageView = ZStack(alignment: .top) {
                menuBar
                // The hardware notch.
                UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9).fill(.black)
                    .frame(width: 179, height: 32)
                IslandView(display: display, stage: stage).islandEnvironment(h.context.hud)
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .top)
            try Render.baseline(stageView, id: .island, state: name, size: canvas, frame: .bare, margin: 0)
            guard let legacyDir else { continue }
            let view = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.35, green: 0.45, blue: 0.62), Color(red: 0.62, green: 0.5, blue: 0.55)],
                               startPoint: .top, endPoint: .bottom)
                stageView
            }
            .frame(width: canvas.width, height: canvas.height)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                Issue.record("render failed: \(name)")
                continue
            }
            try png.write(to: legacyDir.appendingPathComponent("island-\(name).png"))
        }
    }

    private var menuBar: some View {
        HStack(spacing: 18) {
            Image(systemName: "apple.logo").font(.system(size: 14, weight: .semibold))
            Text("Finder").fontWeight(.bold)
            Text("File")
            Text("Edit")
            Spacer()
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Text("Tue 1 Dec 14:06")
        }
        .font(.system(size: 13))
        .foregroundStyle(.black.opacity(0.85))
        .padding(.horizontal, 14)
        .frame(height: 33)
        .background(Color.white.opacity(0.55))
    }
}
