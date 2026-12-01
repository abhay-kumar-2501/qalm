import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// Renders the menu bar readout (each cell style, light and dark, a caution state) and its
/// dropdown panel to PNG files for design review
/// (`QALM_READOUT_SNAPSHOTS=<dir> scripts/test.sh --filter ReadoutSnapshotRenders`).
/// Off unless the variable is set; it asserts nothing about pixels.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_READOUT_SNAPSHOTS"] != nil))
struct ReadoutSnapshotRenders {
    let now = Date()
    var dir: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_READOUT_SNAPSHOTS"] ?? ".") }

    func hub() -> FakeSensorHub {
        var catalog = cellCatalog()
        catalog += [
            cellDescriptor("cpu.load.pCluster", unit: .percent, title: "P-cluster load", short: "PCL", range: 0...100),
            cellDescriptor("cpu.load.eCluster", unit: .percent, title: "E-cluster load", short: "ECL", range: 0...100),
        ]
        let hub = FakeSensorHub(catalog: catalog)
        let values: [String: Double] = [
            "power.systemLoad": 7.1, "battery.power": 21.6, "thermal.soc.max": 41, "battery.percent": 82,
            "cpu.load.total": 23, "memory.pressure": 38, "network.down": 1_200_000, "network.up": 34_000,
            "cpu.load.pCluster": 31, "cpu.load.eCluster": 12, "power.systemIn": 28.6,
        ]
        for (id, value) in values {
            // Ten minutes of wandering history ending at the value.
            hub.setHistory(MetricID(id), (0..<120).map { i in
                let t = Double(i) - 119
                return MetricSample(date: now.addingTimeInterval(t * 5),
                                    value: min(id == "battery.percent" ? 100 : .infinity,
                                               max(0, value * (1 + 0.2 * sin(t / 9) + 0.06 * sin(t / 2.3)))))
            })
            hub.publish([MetricReading(id: MetricID(id), value: .number(value), date: now)])
        }
        hub.publish([MetricReading(id: "cpu.load.perCore", value: .vector([12, 8, 5, 4, 3, 2, 64, 48, 37, 22]), date: now)])
        hub.publish([MetricReading(id: "cpu.coreMap", value: .text("E 0–5 · P 6–9"), date: now)])
        return hub
    }

    @Test func renderReadouts() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let h = hub()
        let cases: [(String, [ReadoutPin], [String: String])] = [
            ("value", [ReadoutPin(metric: "power.systemLoad", format: .glyph), ReadoutPin(metric: "thermal.soc.max", format: .glyph),
                       ReadoutPin(metric: "battery.percent", format: .glyph)], [:]),
            ("ring", [ReadoutPin(metric: "cpu.load.total"), ReadoutPin(metric: "battery.percent")],
             ["cpu.load.total": "ring", "battery.percent": "ring"]),
            ("bar", [ReadoutPin(metric: "cpu.load.total"), ReadoutPin(metric: "memory.pressure")],
             ["cpu.load.total": "bar", "memory.pressure": "bar"]),
            ("trend", [ReadoutPin(metric: "power.systemLoad"), ReadoutPin(metric: "thermal.soc.max")],
             ["power.systemLoad": "trend", "thermal.soc.max": "trend"]),
            ("cores", [ReadoutPin(metric: "cpu.load.perCore"), ReadoutPin(metric: "cpu.load.total")],
             ["cpu.load.perCore": "cores"]),
            ("pair", [ReadoutPin(metric: "network.down"), ReadoutPin(metric: "cpu.load.pCluster")],
             ["network.down": "pair", "cpu.load.pCluster": "pair"]),
        ]
        for (name, fields, styles) in cases {
            let row = cells(hub: h, fields: fields, styles: styles, colour: true, now: now)
            for dark in [false, true] {
                try write(bar(row, dark: dark), "readout-\(name)-\(dark ? "dark" : "light")")
            }
        }
        // A caution state: SoC at 90 °C (orange, with the warning mark) and battery at 8% (red).
        h.publish([MetricReading(id: "thermal.soc.max", value: .number(90), date: now),
                   MetricReading(id: "battery.percent", value: .number(8), date: now)])
        let caution = cells(hub: h, fields: cases[0].1, styles: [:], colour: true, now: now)
        for dark in [false, true] {
            try write(bar(caution, dark: dark), "readout-caution-\(dark ? "dark" : "light")")
        }
    }

    @Test func renderPanel() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let h = hub()
        let fields = [ReadoutPin(metric: "power.systemLoad", format: .glyph), ReadoutPin(metric: "thermal.soc.max"),
                      ReadoutPin(metric: "battery.percent"), ReadoutPin(metric: "network.down")]
        let model = ReadoutPanelModel(hub: h, fields: fields, clock: { now })
        for dark in [false, true] {
            let view = ReadoutPanelView(model: model)
                .padding(.vertical, 4)
                .background(dark ? Color(white: 0.17) : Color(white: 0.95))
                .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.nsImage else { Issue.record("panel render failed"); continue }
            try write(image, "readout-panel-\(dark ? "dark" : "light")")
        }
    }

    /// The readout image on a faux menu bar strip, tinted as the menu bar tints a template image.
    func bar(_ row: [ReadoutCellSpec], dark: Bool) -> NSImage {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let image = ReadoutImage.image(row, appearance: appearance)
        let size = NSSize(width: image.size.width + 120, height: 24)
        let result = NSImage(size: size)
        result.lockFocus()
        (dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        let ink = dark ? NSColor(white: 0.96, alpha: 1) : NSColor(white: 0.08, alpha: 1)
        let origin = NSPoint(x: 12, y: (size.height - image.size.height) / 2)
        if image.isTemplate {
            let tinted = NSImage(size: image.size)
            tinted.lockFocus()
            image.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            ink.set()
            NSRect(origin: .zero, size: image.size).fill(using: .sourceAtop)
            tinted.unlockFocus()
            tinted.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        } else {
            appearance.performAsCurrentDrawingAppearance {
                image.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
        // A neighbouring menu bar item for scale.
        let clock = NSAttributedString(string: "Tue 1 Dec 14:06",
                                       attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
        clock.draw(at: NSPoint(x: origin.x + image.size.width + 12, y: (size.height - clock.size().height) / 2))
        result.unlockFocus()
        return result
    }

    func write(_ image: NSImage, _ name: String) throws {
        // Rasterise at 2x.
        let size = image.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }
}
