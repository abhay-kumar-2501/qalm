import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmTelemetry

/// Renders the inspector v2 and Table mode to PNG files for design review
/// (`QALM_TELEMETRY_SNAPSHOTS=<dir> scripts/test.sh --filter InspectorSnapshotRenders`).
/// Off unless the variable is set; it asserts nothing about pixels.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_TELEMETRY_SNAPSHOTS"] != nil))
struct InspectorSnapshotRenders {
    @Test func renderInspectorAndTable() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_TELEMETRY_SNAPSHOTS"] ?? ".")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let inspector = InspectorScenario(.rich)
            try write(OffscreenRender.draw(InspectorView(model: inspector.model), size: CGSize(width: 300, height: 830), dark: dark),
                      to: dir.appendingPathComponent("inspector-\(suffix).png"))
            inspector.model.shutDown()

            // Table mode on the Battery & power page, the electrical rows sorted as the page lists them.
            let table = InspectorScenario(.rich)
            table.model.navigate(to: "battery.voltage")
            table.model.select("battery.power")
            table.model.viewMode = .table
            try write(OffscreenRender.draw(MetricTable(model: table.model), size: CGSize(width: 780, height: 300), dark: dark),
                      to: dir.appendingPathComponent("table-\(suffix).png"))
            table.model.shutDown()
        }
    }

    private func write(_ rep: NSBitmapImageRep, to url: URL) throws {
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}
