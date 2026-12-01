import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// Draws an image into a 2x bitmap and returns the mean RGB of its visible pixels and their count.
@MainActor func inkStats(_ image: NSImage, appearance: NSAppearance) -> (count: Int, brightness: Double, redness: Double) {
    let size = image.size
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return (0, 0, 0) }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance {
        image.draw(in: NSRect(origin: .zero, size: size))
    }
    NSGraphicsContext.restoreGraphicsState()
    var count = 0
    var brightness = 0.0
    var redness = 0.0
    for x in 0..<rep.pixelsWide {
        for y in 0..<rep.pixelsHigh {
            guard let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.5 else { continue }
            count += 1
            brightness += Double(color.redComponent + color.greenComponent + color.blueComponent) / 3
            redness += Double(color.redComponent - color.blueComponent)
        }
    }
    return count == 0 ? (0, 0, 0) : (count, brightness / Double(count), redness / Double(count))
}

@MainActor @Suite struct ReadoutImageTests {
    let light = NSAppearance(named: .aqua)!
    let dark = NSAppearance(named: .darkAqua)!

    func harness(_ fields: [ReadoutPin], styles: [String: String] = [:]) -> ReadoutContextHarness {
        let h = ReadoutContextHarness(catalog: cellCatalog())
        h.settings.set(.readoutPinnedFields, fields)
        h.settings.set(.readoutCellStyles, styles)
        return h
    }

    func row(_ values: [String: Double], colour: Bool = true) -> [ReadoutCellSpec] {
        let hub = FakeSensorHub(catalog: cellCatalog())
        for (id, value) in values { hub.publish(MetricID(id), .number(value)) }
        let fields = [ReadoutPin(metric: "power.systemLoad", format: .glyph), ReadoutPin(metric: "thermal.soc.max", format: .glyph),
                      ReadoutPin(metric: "battery.percent")]
        return cells(hub: hub, fields: fields, styles: ["battery.percent": "ring"], colour: colour)
    }

    @Test func normalCellsMakeATemplateImage() {
        let cells = row(["power.systemLoad": 7.1, "thermal.soc.max": 41, "battery.percent": 82])
        #expect(ReadoutImage.isTemplate(cells))
        let image = ReadoutImage.image(cells, appearance: light)
        #expect(image.isTemplate)
    }

    @Test func cautionMakesANonTemplateImageWithTheStateColour() {
        let cells = row(["power.systemLoad": 7.1, "thermal.soc.max": 90, "battery.percent": 82])
        #expect(!ReadoutImage.isTemplate(cells))
        let image = ReadoutImage.image(cells, appearance: light)
        #expect(!image.isTemplate)
        // Orange ink is present: the mean is redder than the plain readout.
        let calm = inkStats(ReadoutImage.image(row(["power.systemLoad": 7.1, "thermal.soc.max": 41, "battery.percent": 82]),
                                               appearance: light), appearance: light)
        let hot = inkStats(image, appearance: light)
        #expect(hot.redness > calm.redness + 0.02)
        // Colour by state off: template again.
        #expect(ReadoutImage.isTemplate(row(["thermal.soc.max": 101], colour: false)))
    }

    @Test func imageSizeEqualsTheLayoutWidth() {
        let cells = row(["power.systemLoad": 7.1, "thermal.soc.max": 41, "battery.percent": 82])
        let image = ReadoutImage.image(cells, appearance: light)
        #expect(image.size.width == ReadoutCellLayout.width(of: cells))
        #expect(image.size.height == 22)
        #expect(ReadoutImage.size(for: cells) == image.size)
    }

    @Test func rendersInLightAndDarkAppearances() {
        let normal = row(["power.systemLoad": 7.1, "thermal.soc.max": 41, "battery.percent": 82])
        for appearance in [light, dark] {
            #expect(inkStats(ReadoutImage.image(normal, appearance: appearance), appearance: appearance).count > 100)
        }
        // Non-template: normal ink is labelColor resolved per appearance, dark on light and light on dark.
        let caution = row(["power.systemLoad": 7.1, "thermal.soc.max": 90, "battery.percent": 82])
        let onLight = inkStats(ReadoutImage.image(caution, appearance: light), appearance: light)
        let onDark = inkStats(ReadoutImage.image(caution, appearance: dark), appearance: dark)
        #expect(onLight.count > 100 && onDark.count > 100)
        #expect(onDark.brightness > onLight.brightness + 0.3)
    }

    @Test func everyStyleDraws() {
        let hub = FakeSensorHub(catalog: cellCatalog())
        let now = Date()
        hub.setHistory("thermal.soc.max", (0..<24).map { MetricSample(date: now.addingTimeInterval(Double($0 - 23) * 5), value: 40 + Double($0)) })
        for (id, value) in ["thermal.soc.max": 63.0, "battery.percent": 64, "cpu.load.total": 30, "network.down": 1_200_000, "network.up": 34_000] {
            hub.publish(MetricID(id), .number(value), date: now)
        }
        hub.publish("cpu.load.perCore", .vector([90, 80, 70, 60, 10, 10, 5, 5, 0, 0]), date: now)
        hub.publish("cpu.coreMap", .text("E 0–5 · P 6–9"), date: now)
        let styles = ["battery.percent": "ring", "cpu.load.total": "bar", "thermal.soc.max": "trend",
                      "cpu.load.perCore": "cores", "network.down": "pair"]
        for (metric, style) in styles {
            let cell = cells(hub: hub, fields: [ReadoutPin(metric: MetricID(metric))], styles: styles, now: now)
            #expect(cell.count == 1)
            let stats = inkStats(ReadoutImage.image(cell, appearance: light), appearance: light)
            #expect(stats.count > 20, "\(style) drew nothing")
        }
    }

    // MARK: Display dedupe (through the controller, without a status item)

    @Test func unchangedPayloadGivesAnEqualDisplay() {
        let h = harness([ReadoutPin(metric: "battery.percent"), ReadoutPin(metric: "cpu.load.perCore")],
                        styles: ["battery.percent": "ring", "cpu.load.perCore": "cores"])
        h.hub.publish("battery.percent", .number(82))
        h.hub.publish("cpu.load.perCore", .vector([50, 50, 50, 50]))
        let readout = MenuBarReadoutController(context: h.context)
        readout.reloadFields()
        let first = readout.currentDisplay()
        // The same values again, later: equal.
        h.hub.publish("battery.percent", .number(82))
        #expect(readout.currentDisplay() == first)
        // Core bars move less than one of 12 levels: the picture is the same, so equal.
        h.hub.publish("cpu.load.perCore", .vector([51, 52, 49, 50]))
        #expect(readout.currentDisplay() == first)
        // A visible change: not equal.
        h.hub.publish("cpu.load.perCore", .vector([90, 52, 49, 50]))
        #expect(readout.currentDisplay() != first)
        h.hub.publish("battery.percent", .number(81))
        #expect(readout.currentDisplay().cells[0] != first.cells[0])
    }

    @Test func theAccessibilityValueIsTheReadoutInWords() {
        let h = harness([ReadoutPin(metric: "power.systemLoad"), ReadoutPin(metric: "thermal.soc.max"),
                         ReadoutPin(metric: "battery.percent")])
        h.hub.publish("power.systemLoad", .number(7.1))
        h.hub.publish("thermal.soc.max", .number(90))
        let readout = MenuBarReadoutController(context: h.context)
        readout.reloadFields()
        #expect(readout.spokenReadout()
                == "System load 7.1 watts, SoC temperature 90 degrees Celsius, caution, Battery no reading")
    }
}

/// The readout menu's panel: renders, holds one `.live` subscription only while open.
@MainActor @Suite struct ReadoutPanelTests {
    func harness() -> ReadoutContextHarness {
        let h = ReadoutContextHarness(catalog: cellCatalog())
        let now = Date()
        for id in ["power.systemLoad", "thermal.soc.max", "battery.percent"] {
            h.hub.setHistory(MetricID(id), (0..<60).map { MetricSample(date: now.addingTimeInterval(Double($0 - 59) * 10),
                                                                       value: 20 + 10 * sin(Double($0) / 6)) })
        }
        h.hub.publish("power.systemLoad", .number(7.1))
        h.hub.publish("thermal.soc.max", .number(41))
        h.hub.publish("battery.percent", .number(82))
        h.hub.publish("battery.power", .number(21.6))
        h.hub.publish("power.systemIn", .number(28.6))
        return h
    }

    @Test func panelRendersRowsAndThePowerLine() throws {
        let h = harness()
        let model = ReadoutPanelModel(hub: h.hub, fields: ReadoutDefaults.fields(available: Set(h.hub.catalog.map(\.id))))
        #expect(model.rows.map(\.title) == ["System load", "SoC temperature", "Battery"])
        #expect(model.rows[0].range != nil)
        #expect(model.power.map(\.text) == ["Adapter 28.6\(HUDFormat.thinSpace)W", "Battery +21.6\(HUDFormat.thinSpace)W",
                                            "System 7.1\(HUDFormat.thinSpace)W"])
        let view = NSHostingView(rootView: ReadoutPanelView(model: model))
        let size = view.fittingSize
        #expect(size.width == ReadoutPanelView.width)
        #expect(size.height >= 3 * 40)
        let renderer = ImageRenderer(content: ReadoutPanelView(model: model))
        #expect(renderer.nsImage != nil)
    }

    @Test func onBatteryThePowerLineShowsTimeLeft() {
        let h = harness()
        h.hub.publish("power.systemIn", .number(0))
        h.hub.publish("battery.power", .number(-7.1))
        h.hub.catalog.append(cellDescriptor("battery.timeRemaining", unit: .seconds, keepsHistory: false))
        h.hub.publish("battery.timeRemaining", .number(18_720))
        let model = ReadoutPanelModel(hub: h.hub, fields: [ReadoutPin(metric: "battery.percent")])
        #expect(model.power.map(\.text) == ["Battery −7.1\(HUDFormat.thinSpace)W", "System 7.1\(HUDFormat.thinSpace)W"])
        #expect(model.powerTail == "5 h 12 min left")
    }

    @Test func theMenuHoldsALiveSubscriptionOnlyWhileOpen() throws {
        let h = harness()
        let readout = MenuBarReadoutController(context: h.context)
        readout.reloadFields()
        let menu = NSMenu()
        readout.menuNeedsUpdate(menu)
        #expect(menu.items.first?.title == "Readout")
        #expect(!h.hub.activeSubscriptions.contains { $0.demand == .live })
        readout.menuWillOpen(menu)
        let panel = try #require(readout.openPanel)
        #expect(panel.isLive)
        #expect(h.hub.activeSubscriptions.filter { $0.demand == .live }.count == 1)
        #expect(menu.items.first?.view != nil)
        readout.menuDidClose(menu)
        #expect(readout.openPanel == nil)
        #expect(menu.items.first?.view == nil)
        #expect(!h.hub.activeSubscriptions.contains { $0.demand == .live })
    }

    @Test func sparklineBreaksAtGapsAndDecimates() {
        let now = Date()
        var samples = (0..<10).map { MetricSample(date: now.addingTimeInterval(Double($0 - 60)), value: Double($0)) }
        samples += (0..<10).map { MetricSample(date: now.addingTimeInterval(Double($0 - 10)), value: Double($0)) }
        let runs = ReadoutSparkline.points(samples, window: 600, now: now, size: CGSize(width: 150, height: 14))
        #expect(runs.count == 2)
        let dense = (0..<2_400).map { MetricSample(date: now.addingTimeInterval(Double($0) / 4 - 600), value: Double($0 % 7)) }
        #expect(ReadoutSparkline.decimate(dense, columns: 150, start: now.addingTimeInterval(-600), window: 600).count <= 300)
    }
}
