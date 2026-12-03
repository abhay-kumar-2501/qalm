import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmScale

/// Renders the Scale panel in its main states to PNG files for design review
/// (`QALM_SCALE_SNAPSHOTS=<dir> scripts/test.sh --filter ScaleSnapshotRenders`). Off unless the
/// variable is set; it asserts nothing about pixels. The panel is drawn over a flat window
/// background, standing in for the glass the window draws. `scripts/render.sh --baseline` also
/// runs it, writing `baseline/scale/scale-<state>-<variant>.png` through the render kit.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_SCALE_SNAPSHOTS"] != nil
                           || Render.baselineEnabled))
struct ScaleSnapshotRenders {
    let size = ScalePanelView.panelSize

    @Test func renderEveryState() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_SCALE_SNAPSHOTS"] ?? ".")
        if Self.legacy { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

        let stable = ScaleFixtures.stableTwoContacts()
        try write(ScaleFixtures.panel(stable), "scale-main-stable", dir)
        try write(ScaleFixtures.panel(stable), "scale-main-stable-dark", dir, dark: true)
        try write(ScaleFixtures.panel(ScaleFixtures.noContact()), "scale-no-contact", dir)
        try write(ScaleFixtures.panel(ScaleFixtures.overRange()), "scale-over-range", dir)
        try write(ScaleFixtures.panel(ScaleFixtures.relative()), "scale-relative-fallback", dir)
        let (placeRig, place) = ScaleFixtures.calibrationPlaceMass()
        try write(ScaleFixtures.panel(placeRig, mode: .calibrate, calibration: place), "scale-calibrate-place", dir)
        let (reviewRig, review) = ScaleFixtures.calibrationReview()
        try write(ScaleFixtures.panel(reviewRig, mode: .calibrate, calibration: review), "scale-calibrate-review", dir)
        try write(ScaleFixtures.panel(ScaleFixtures.history(), mode: .history), "scale-history", dir)
        try write(ScaleInspector(session: stable.session, maxRaw: 300, openAbout: {}),
                  "scale-inspector", dir, size: CGSize(width: ScaleInspector.width, height: ScaleInspector.height))
    }

    static var legacy: Bool { ProcessInfo.processInfo.environment["QALM_SCALE_SNAPSHOTS"] != nil }

    private func write<V: View>(_ view: V, _ name: String, _ dir: URL, dark: Bool = false, size: CGSize? = nil) throws {
        let size = size ?? self.size
        if !dark {
            // "scale-main-stable" -> state "main-stable".
            try Render.baseline(view.environment(\.scaleInertRendering, true), id: .scale,
                                state: String(name.dropFirst("scale-".count)), size: size, maxBytes: 600_000)
        }
        guard Self.legacy else { return }
        guard let rep = ScaleRender.bitmap(view, size: size, dark: dark, scale: 2),
              let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("render failed: \(name)")
            return
        }
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }
}
